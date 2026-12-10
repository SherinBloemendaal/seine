import Darwin
import Synchronization
@testable import SeineKit

/// Reads a stream to its end and gives everything it carried.
func all<Event: Sendable>(_ stream: AsyncStream<Event>) async -> [Event] {
    var events: [Event] = []
    for await event in stream { events.append(event) }
    return events
}

/// An ICMP error message as a router sends it: the header, then the start of the packet it
/// is about (an IP header to `destination` followed by the first eight bytes of `request`).
func icmpError(type: UInt8, code: UInt8 = 0, quoting request: [UInt8], to destination: IPv4Address) -> [UInt8] {
    var quoted = [UInt8](repeating: 0, count: 20)
    quoted[0] = 0x45
    quoted[8] = 1
    quoted[9] = 1
    quoted[12...15] = [192, 168, 1, 20]
    quoted[16...19] = destination.octets[...]
    var message: [UInt8] = [type, code, 0, 0, 0, 0, 0, 0] + quoted + request.prefix(8)
    let sum = ICMPEcho.checksum(message)
    message[2] = UInt8(sum >> 8)
    message[3] = UInt8(sum & 0xFF)
    return message
}

/// A ping socket that hears the answers to somebody else's ping of the same host: every reply
/// carries the right sequence number but another identifier.
final class OverhearingPingSocket: PingSocket {
    let incoming: AsyncStream<PingDatagram>
    private let continuation: AsyncStream<PingDatagram>.Continuation
    private let count = Mutex(0)

    init() {
        (incoming, continuation) = AsyncStream.makeStream(of: PingDatagram.self)
    }

    var sentCount: Int { count.withLock { $0 } }

    func send(_ packet: [UInt8], to address: IPv4Address) {
        count.withLock { $0 += 1 }
        var foreign = packet
        foreign[4] ^= 0xFF
        continuation.yield(PingDatagram(bytes: wrappedInIPHeader(echoReply(to: foreign)), source: address, receivedAt: .now))
    }

    func close() {
        continuation.finish()
    }
}

struct OverhearingPingSockets: PingSocketProviding {
    var socket: OverhearingPingSocket

    func open() throws(SocketError) -> any PingSocket {
        socket
    }
}

/// A trace socket on a route that only exists in memory.
final class FakeTraceSocket: TraceSocket {
    struct Sent: Equatable {
        var address: IPv4Address
        var sequence: UInt16
        var timeToLive: Int
    }

    private struct State {
        var sent: [Sent] = []
        var isClosed = false
    }

    let incoming: AsyncStream<PingDatagram>
    private let continuation: AsyncStream<PingDatagram>.Continuation
    private let state = Mutex(State())
    /// The router at each step, the first one first. Nil is a router that stays silent.
    private let route: [IPv4Address?]
    private let target: IPv4Address
    /// The step at which the router says the target cannot be reached, if any.
    private let deadEnd: Int?
    /// Whether the target answers. A target that does not is silent at every step past the route.
    private let targetAnswers: Bool

    init(route: [IPv4Address?], target: IPv4Address, deadEnd: Int? = nil, targetAnswers: Bool = true) {
        (incoming, continuation) = AsyncStream.makeStream(of: PingDatagram.self)
        self.route = route
        self.target = target
        self.deadEnd = deadEnd
        self.targetAnswers = targetAnswers
    }

    var sent: [Sent] { state.withLock { $0.sent } }
    var isClosed: Bool { state.withLock { $0.isClosed } }

    func send(_ packet: [UInt8], to address: IPv4Address, timeToLive: Int) {
        let sequence = UInt16(packet[6]) << 8 | UInt16(packet[7])
        state.withLock { $0.sent.append(Sent(address: address, sequence: sequence, timeToLive: timeToLive)) }
        guard address == target else { return }
        if timeToLive <= route.count {
            guard let router = route[timeToLive - 1] else { return }
            let type: UInt8 = deadEnd == timeToLive ? 3 : 11
            let message = icmpError(type: type, code: type == 3 ? 1 : 0, quoting: packet, to: address)
            continuation.yield(PingDatagram(bytes: wrappedInIPHeader(message), source: router, receivedAt: .now))
        } else if targetAnswers {
            continuation.yield(PingDatagram(bytes: wrappedInIPHeader(echoReply(to: packet)), source: target, receivedAt: .now))
        }
    }

    func close() {
        state.withLock { $0.isClosed = true }
        continuation.finish()
    }
}

struct FakeTraceSockets: TraceSocketProviding {
    /// Nil stands for an environment that forbids the socket.
    var socket: FakeTraceSocket?

    func open() throws(SocketError) -> any TraceSocket {
        guard let socket else { throw SocketError(code: EPERM) }
        return socket
    }
}

/// Remembers what was broadcast instead of sending it.
final class FakeBroadcaster: BroadcastSending {
    struct Sent: Equatable {
        var datagram: [UInt8]
        var address: IPv4Address
        var port: UInt16
    }

    private let log = Mutex<[Sent]>([])
    /// The copy from which on sending fails, counted from zero. Nil means it never fails.
    private let failsFrom: Int?

    init(failsFrom: Int? = nil) {
        self.failsFrom = failsFrom
    }

    var sent: [Sent] { log.withLock { $0 } }

    func broadcast(_ datagram: [UInt8], to address: IPv4Address, port: UInt16) throws(WakeError) {
        let count = log.withLock { $0.count }
        if let failsFrom, count >= failsFrom { throw .sendFailed(code: EHOSTUNREACH) }
        log.withLock { $0.append(Sent(datagram: datagram, address: address, port: port)) }
    }
}

/// A resolver that answers from memory.
final class FakeDNS: DNSQuerying {
    struct Question: Hashable {
        var name: String
        var type: UInt16
    }

    private let answers: [Question: [DNSRawRecord]]
    private let failure: DNSError?
    /// How long every question takes. Ends early, with `cancelled`, when the task is cancelled.
    private let delay: Duration
    private let log = Mutex<[Question]>([])

    init(_ answers: [Question: [DNSRawRecord]] = [:], failure: DNSError? = nil, delay: Duration = .zero) {
        self.answers = answers
        self.failure = failure
        self.delay = delay
    }

    var asked: [Question] { log.withLock { $0 } }

    func records(for name: String, type: UInt16, timeout: Duration) async throws(DNSError) -> [DNSRawRecord] {
        let question = Question(name: name, type: type)
        log.withLock { $0.append(question) }
        if delay > .zero {
            do { try await Task.sleep(for: min(delay, timeout)) } catch { throw .cancelled }
            if delay > timeout { throw .timeout }
        }
        if let failure { throw failure }
        guard let records = answers[question] else { throw .notFound }
        return records
    }
}

struct FakeDNSConfiguration: DNSConfigurationReading {
    var configuration = DNSConfiguration()

    func dnsConfiguration() async -> DNSConfiguration {
        configuration
    }
}

struct FakeInterfaceFacts: InterfaceFactsReading {
    var facts: [String: InterfaceFacts] = [:]

    func facts(forInterface name: String) async -> InterfaceFacts {
        facts[name] ?? InterfaceFacts()
    }
}

/// A domain name in wire format: every label with its length in front, closed by a zero.
func wireName(_ name: String) -> [UInt8] {
    name.split(separator: ".").flatMap { [UInt8($0.utf8.count)] + Array($0.utf8) } + [0]
}
