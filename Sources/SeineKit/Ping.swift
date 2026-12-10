import Darwin
import Dispatch
import Synchronization

/// What a ping socket received, with the moment it arrived.
struct PingDatagram: Sendable {
    var bytes: [UInt8]
    var source: IPv4Address
    var receivedAt: ContinuousClock.Instant
}

/// The one socket all echo requests of a scan go out on. A protocol so the scanner can be
/// tested with a network that answers from memory.
protocol PingSocket: Sendable {
    /// Everything the socket receives. Ends when the socket is closed. For one reader.
    var incoming: AsyncStream<PingDatagram> { get }

    /// Sends one packet. Never blocks. A packet that cannot be sent (no room, no route) is
    /// dropped: to the scan that is the same as a host that does not answer.
    func send(_ packet: [UInt8], to address: IPv4Address)

    /// Stops receiving and gives the socket back to the system. Safe to call more than once.
    func close()
}

/// Opens the ping socket for a scan.
protocol PingSocketProviding: Sendable {
    /// Throws when the environment does not allow such a socket.
    func open() throws(SocketError) -> any PingSocket
}

/// Opens the real socket.
struct SystemPingSockets: PingSocketProviding {
    func open() throws(SocketError) -> any PingSocket {
        try ICMPSocket()
    }
}

/// An ICMP socket of the datagram kind, which macOS lets any program open: no root needed.
/// It never blocks. Receiving is driven by a dispatch source on its own queue, so no thread
/// ever waits in `recv`.
final class ICMPSocket: PingSocket {
    let incoming: AsyncStream<PingDatagram>

    /// The descriptor while the socket is open. Sending holds the lock, so a send can never
    /// hit a descriptor number that was closed and handed to someone else in the meantime.
    private let descriptor: Mutex<Int32?>
    private let source: any DispatchSourceRead

    init() throws(SocketError) {
        let descriptor: Int32
        switch Sockets.open(type: SOCK_DGRAM, protocol: IPPROTO_ICMP) {
        case let .success(opened): descriptor = opened
        case let .failure(error): throw error
        }
        // Replies to a whole subnet can arrive in one burst. Room for them, so none are lost
        // while the reader is busy.
        var room: Int32 = 512 * 1024
        setsockopt(descriptor, SOL_SOCKET, SO_RCVBUF, &room, socklen_t(MemoryLayout<Int32>.size))

        let (stream, continuation) = AsyncStream.makeStream(of: PingDatagram.self, bufferingPolicy: .bufferingNewest(8192))
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: DispatchQueue(label: "SeineKit.icmp"))
        source.setEventHandler {
            for datagram in ICMPSocket.drain(descriptor) { continuation.yield(datagram) }
        }
        // The descriptor is closed here and nowhere else: only after the source has let go of
        // it is it safe to give back.
        source.setCancelHandler {
            Darwin.close(descriptor)
            continuation.finish()
        }
        source.resume()

        incoming = stream
        self.descriptor = Mutex(descriptor)
        self.source = source
    }

    deinit {
        close()
    }

    func send(_ packet: [UInt8], to address: IPv4Address) {
        descriptor.withLock { descriptor in
            guard let descriptor else { return }
            _ = Sockets.withAddress(address, port: 0) { destination, length in
                sendto(descriptor, packet, packet.count, 0, destination, length)
            }
        }
    }

    /// Sends one packet that may pass at most `timeToLive` routers. The limit is set on the
    /// socket and stays for later sends, so a socket used this way is not shared with plain
    /// pings. Setting the limit and sending happen under one lock: no other send gets in between.
    func send(_ packet: [UInt8], to address: IPv4Address, timeToLive: Int) {
        descriptor.withLock { descriptor in
            guard let descriptor else { return }
            var limit = Int32(min(max(timeToLive, 1), 255))
            guard setsockopt(descriptor, IPPROTO_IP, IP_TTL, &limit, socklen_t(MemoryLayout<Int32>.size)) == 0 else { return }
            _ = Sockets.withAddress(address, port: 0) { destination, length in
                sendto(descriptor, packet, packet.count, 0, destination, length)
            }
        }
    }

    func close() {
        let wasOpen = descriptor.withLock { descriptor in
            defer { descriptor = nil }
            return descriptor != nil
        }
        if wasOpen { source.cancel() }
    }

    /// Reads everything that is waiting on the socket, without blocking.
    private static func drain(_ descriptor: Int32) -> [PingDatagram] {
        var datagrams: [PingDatagram] = []
        var buffer = [UInt8](repeating: 0, count: 2048)
        while true {
            var sender = sockaddr_in()
            var senderLength = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = buffer.withUnsafeMutableBytes { bytes in
                withUnsafeMutablePointer(to: &sender) { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        recvfrom(descriptor, bytes.baseAddress, bytes.count, 0, $0, &senderLength)
                    }
                }
            }
            // Nothing left (or the socket failed): the source calls again when there is more.
            guard count > 0 else { return datagrams }
            datagrams.append(PingDatagram(
                bytes: Array(buffer.prefix(count)),
                source: IPv4Address(rawValue: UInt32(bigEndian: sender.sin_addr.s_addr)),
                receivedAt: .now
            ))
        }
    }
}

/// Pings a list of hosts over one socket: sends at a bounded rate, matches the replies,
/// retries the silent ones and reports each host once.
actor PingSweep {
    private var plan: PingPlan
    private let socket: any PingSocket
    private let identifier: UInt16
    private let beat: Duration

    /// - Parameters:
    ///   - packetsPerSecond: The send rate. Bounded so the scan does not flood the network, and
    ///     so the kernel's send buffer and the devices' rate limits are not overrun.
    ///   - concurrentPings: The most requests that wait for their answer at the same time.
    init(
        hosts: [IPv4Address],
        socket: any PingSocket,
        timeout: Duration,
        retries: Int,
        packetsPerSecond: Int,
        concurrentPings: Int = .max,
        beat: Duration = .milliseconds(20)
    ) {
        let beatsPerSecond = max(1, Int(Duration.seconds(1) / beat))
        plan = PingPlan(
            hosts: hosts,
            timeout: timeout,
            retries: retries,
            sendsPerTick: max(1, packetsPerSecond / beatsPerSecond),
            firstSequence: UInt16.random(in: .min ... .max),
            maximumWaiting: concurrentPings
        )
        self.socket = socket
        self.beat = beat
        identifier = UInt16.random(in: .min ... .max)
    }

    /// Runs until every host has replied or timed out, or the task is cancelled. `report` is
    /// called once per host.
    /// - Parameter timeToLive: Called after `report` for a reply that came with its IP header,
    ///   with the time to live it arrived with.
    func run(
        timeToLive: (@Sendable (IPv4Address, Int) async -> Void)? = nil,
        report: @escaping @Sendable (PingOutcome) async -> Void
    ) async {
        await withTaskGroup(of: Void.self) { group in
            let incoming = socket.incoming
            group.addTask {
                for await datagram in incoming {
                    guard let outcome = await self.accept(datagram) else { continue }
                    await report(outcome)
                    if let timeToLive, let hops = ICMPMessage.parse(datagram.bytes)?.timeToLive {
                        await timeToLive(datagram.source, hops)
                    }
                }
            }
            while !Task.isCancelled {
                let step = advance()
                for address in step.timedOut { await report(.timeout(address)) }
                if step.isFinished { break }
                do { try await Task.sleep(for: beat) } catch { break }
            }
            group.cancelAll()
        }
    }

    /// One beat of the plan: sends what it asks for.
    private func advance() -> PingPlan.Step {
        let step = plan.tick(at: .now)
        for send in step.sends {
            socket.send(ICMPEcho.request(identifier: identifier, sequence: send.sequence), to: send.address)
        }
        return step
    }

    /// Replies are matched on the sender's address and the sequence number. The identifier is
    /// not compared: on a datagram ICMP socket some systems replace it with their own.
    private func accept(_ datagram: PingDatagram) -> PingOutcome? {
        guard let reply = ICMPEcho.reply(in: datagram.bytes),
              let roundTrip = plan.receive(from: datagram.source, sequence: reply.sequence, at: datagram.receivedAt)
        else { return nil }
        return .reply(datagram.source, roundTrip: roundTrip)
    }
}
