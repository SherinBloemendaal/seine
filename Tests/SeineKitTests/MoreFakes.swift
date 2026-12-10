import Darwin
import Foundation
import Synchronization
import Testing
@testable import SeineKit

/// NetBIOS names from memory, and a count of who was asked.
final class FakeNetBIOS: NetBIOSResolving {
    let names: [IPv4Address: String]
    let inFlight = InFlight()
    private let log = Mutex<[IPv4Address]>([])

    init(names: [IPv4Address: String] = [:]) {
        self.names = names
    }

    var asked: [IPv4Address] { log.withLock { $0.sorted() } }

    func name(of address: IPv4Address, timeout: Duration) async -> String? {
        log.withLock { $0.append(address) }
        return await inFlight.track { names[address] }
    }
}

/// One record for a hand built DNS answer.
struct WireRecord {
    var type: UInt16
    var recordClass: UInt16 = 1
    var ttl: UInt32 = 60
    var data: [UInt8]
    /// The owner of the record. Nil points back to the name in the question.
    var name: String?
}

/// Builds the answer a server would give to `query`: the same number and question, and the
/// records after it.
func dnsReply(
    to query: [UInt8],
    records: [WireRecord] = [],
    code: UInt8 = 0,
    isTruncated: Bool = false,
    id: UInt16? = nil
) -> [UInt8] {
    var reply = Array(query.prefix(2))
    if let id { reply = [UInt8(id >> 8), UInt8(id & 0xFF)] }
    reply += [0x81 | (isTruncated ? 0x02 : 0), 0x80 | code, 0, 1, UInt8(records.count >> 8), UInt8(records.count & 0xFF), 0, 0, 0, 0]
    reply += query.dropFirst(12)
    for record in records {
        // 0xC00C is a pointer to byte 12, where the name of the question starts.
        reply += record.name.map(wireName) ?? [0xC0, 0x0C]
        reply += [UInt8(record.type >> 8), UInt8(record.type & 0xFF), UInt8(record.recordClass >> 8), UInt8(record.recordClass & 0xFF)]
        reply += [UInt8(record.ttl >> 24), UInt8(record.ttl >> 16 & 0xFF), UInt8(record.ttl >> 8 & 0xFF), UInt8(record.ttl & 0xFF)]
        reply += [UInt8(record.data.count >> 8), UInt8(record.data.count & 0xFF)] + record.data
    }
    return reply
}

/// A transport that answers from a closure and remembers what it carried.
final class FakeDNSTransport: DNSTransport {
    struct Exchange: Equatable {
        var query: [UInt8]
        var server: IPv4Address
        var port: UInt16
        var channel: DNSChannel
        var timeout: Duration
    }

    private let log = Mutex<[Exchange]>([])
    /// The messages that arrive for a query, in order. The first one the caller accepts is
    /// the answer; when none is, the exchange times out, as a real one would.
    private let arrivals: @Sendable ([UInt8], DNSChannel) -> [[UInt8]]
    private let failure: DNSError?

    init(failure: DNSError? = nil, arrivals: @escaping @Sendable ([UInt8], DNSChannel) -> [[UInt8]] = { _, _ in [] }) {
        self.failure = failure
        self.arrivals = arrivals
    }

    var exchanges: [Exchange] { log.withLock { $0 } }

    func exchange(
        _ query: [UInt8],
        with server: IPv4Address,
        port: UInt16,
        over channel: DNSChannel,
        timeout: Duration,
        accepting: @escaping @Sendable ([UInt8]) -> Bool
    ) async throws(DNSError) -> [UInt8] {
        log.withLock { $0.append(Exchange(query: query, server: server, port: port, channel: channel, timeout: timeout)) }
        if let failure { throw failure }
        guard let answer = arrivals(query, channel).first(where: accepting) else { throw .timeout }
        return answer
    }
}

/// A tiny DNS server on the loopback address, over UDP and TCP on the same port, that the
/// test itself runs. It answers every query with what the closure gives: each message as one
/// datagram, or one after the other over the connection.
final class LoopbackDNSServer: Sendable {
    let port: UInt16
    private let datagrams: Int32
    private let listener: Int32
    private let task = Mutex<Task<Void, Never>?>(nil)
    private let log = Mutex<[DNSChannel]>([])

    /// The channels the queries came in over, in order.
    var served: [DNSChannel] { log.withLock { $0 } }

    init?(answer: @escaping @Sendable ([UInt8], DNSChannel) -> [[UInt8]]) {
        guard case let .success(datagrams) = Sockets.open(type: SOCK_DGRAM, protocol: IPPROTO_UDP) else { return nil }
        guard case let .success(listener) = Sockets.open(type: SOCK_STREAM, protocol: IPPROTO_TCP) else {
            close(datagrams)
            return nil
        }
        let loopback = IPv4Address(127, 0, 0, 1)
        var name = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let isBound = Sockets.withAddress(loopback, port: 0) { bind(datagrams, $0, $1) } == 0
            && withUnsafeMutablePointer(to: &name) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(datagrams, $0, &length) }
            } == 0
        let port = UInt16(bigEndian: name.sin_port)
        var reuse: Int32 = 1
        setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        guard isBound, Sockets.withAddress(loopback, port: port, { bind(listener, $0, $1) }) == 0, listen(listener, 4) == 0 else {
            close(datagrams)
            close(listener)
            return nil
        }
        self.datagrams = datagrams
        self.listener = listener
        self.port = port
        task.withLock { task in
            task = Task {
                while !Task.isCancelled {
                    self.serveDatagram(on: datagrams, answer: answer)
                    let connection = accept(listener, nil, nil)
                    if connection >= 0 { self.serve(connection, answer: answer) }
                    try? await Task.sleep(for: .milliseconds(1))
                }
                close(datagrams)
                close(listener)
            }
        }
    }

    /// Stops answering and closes both sockets.
    func stop() async {
        let running = task.withLock { task in
            defer { task = nil }
            return task
        }
        running?.cancel()
        await running?.value
    }

    private func serveDatagram(on descriptor: Int32, answer: ([UInt8], DNSChannel) -> [[UInt8]]) {
        var buffer = [UInt8](repeating: 0, count: 2048)
        var sender = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &sender) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sender in
                let count = recvfrom(descriptor, &buffer, buffer.count, 0, sender, &length)
                guard count > 0 else { return }
                log.withLock { $0.append(.datagram) }
                for reply in answer(Array(buffer.prefix(count)), .datagram) {
                    _ = sendto(descriptor, reply, reply.count, 0, sender, length)
                }
            }
        }
    }

    private func serve(_ connection: Int32, answer: ([UInt8], DNSChannel) -> [[UInt8]]) {
        defer { close(connection) }
        // Blocking here, with a bound, keeps the test server simple.
        _ = fcntl(connection, F_SETFL, fcntl(connection, F_GETFL) & ~O_NONBLOCK)
        var patience = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(connection, SOL_SOCKET, SO_RCVTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
        var received: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 2048)
        while received.count < 2 || received.count < 2 + (Int(received[0]) << 8 | Int(received[1])) {
            let count = recv(connection, &buffer, buffer.count, 0)
            guard count > 0 else { return }
            received += buffer.prefix(count)
        }
        log.withLock { $0.append(.stream) }
        for reply in answer(Array(received.dropFirst(2)), .stream) {
            let framed = [UInt8(reply.count >> 8), UInt8(reply.count & 0xFF)] + reply
            _ = send(connection, framed, framed.count, 0)
        }
    }
}

/// A probe of the local network with fixed answers, that remembers what it was asked.
final class FakeLocalNetworkProbe: LocalNetworkProbing {
    private let pathAnswer: LocalNetworkPath
    private let sendError: Int32
    private let log = Mutex<(paths: [IPv4Address], sends: [IPv4Address])>(([], []))

    init(path: LocalNetworkPath, sendError: Int32 = 0) {
        pathAnswer = path
        self.sendError = sendError
    }

    var pathTargets: [IPv4Address] { log.withLock { $0.paths } }
    var sendTargets: [IPv4Address] { log.withLock { $0.sends } }

    func path(to target: IPv4Address, timeout: Duration) async -> LocalNetworkPath {
        log.withLock { $0.paths.append(target) }
        return pathAnswer
    }

    func sendDatagram(to target: IPv4Address) -> Int32 {
        log.withLock { $0.sends.append(target) }
        return sendError
    }
}

/// A source of numbers that looks random and is the same on every run.
struct SteadyNumbers: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state
    }
}
