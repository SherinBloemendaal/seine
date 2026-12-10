import Darwin

/// Why a wake-up packet could not be sent.
public enum WakeError: Error, Hashable, Sendable {
    /// The system does not allow the socket. `code` is the `errno` value.
    case socketUnavailable(code: Int32)
    /// The system refused to send the packet, for example because there is no route to the
    /// broadcast address. `code` is the `errno` value.
    case sendFailed(code: Int32)
    /// The task was cancelled before all packets were sent.
    case cancelled
}

/// Sends one UDP datagram to a broadcast address. A protocol so tests need no network.
protocol BroadcastSending: Sendable {
    func broadcast(_ datagram: [UInt8], to address: IPv4Address, port: UInt16) throws(WakeError)
}

/// Sends over a real UDP socket that is allowed to broadcast. The socket never blocks and is
/// closed again before the call returns.
struct SocketBroadcaster: BroadcastSending {
    func broadcast(_ datagram: [UInt8], to address: IPv4Address, port: UInt16) throws(WakeError) {
        let descriptor: Int32
        switch Sockets.open(type: SOCK_DGRAM, protocol: IPPROTO_UDP) {
        case let .success(opened): descriptor = opened
        case let .failure(error): throw .socketUnavailable(code: error.code)
        }
        defer { close(descriptor) }
        // Without this the kernel refuses to send to a broadcast address.
        var allowed: Int32 = 1
        guard setsockopt(descriptor, SOL_SOCKET, SO_BROADCAST, &allowed, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            throw .socketUnavailable(code: errno)
        }
        let (sent, code) = Sockets.withAddress(address, port: port) { destination, length in
            let sent = sendto(descriptor, datagram, datagram.count, 0, destination, length)
            return (sent, errno)
        }
        guard sent == datagram.count else { throw .sendFailed(code: sent < 0 ? code : EMSGSIZE) }
    }
}

/// Wakes a sleeping device over the network ("Wake-on-LAN") and watches it come up.
public enum WakeOnLAN {
    /// The time between two copies of the packet.
    static let gap: Duration = .milliseconds(100)

    /// The packet that wakes the device with this hardware address: six bytes of `0xFF`, then
    /// the address sixteen times. 102 bytes in all.
    public static func magicPacket(for mac: MACAddress) -> [UInt8] {
        [UInt8](repeating: 0xFF, count: 6) + (0..<16).flatMap { _ in mac.bytes }
    }

    /// Sends the magic packet for `mac` to a broadcast address, so that it reaches the device
    /// whatever address it had before it went to sleep.
    ///
    /// - Parameters:
    ///   - broadcast: The broadcast address of the network the device is on, such as
    ///     `Subnet.broadcast`.
    ///   - port: The UDP port. 9 is the usual one; some devices listen on 7.
    ///   - repeats: How many copies to send, a tenth of a second apart. A single packet can
    ///     get lost. Less than one is read as one.
    public static func send(to mac: MACAddress, broadcast: IPv4Address, port: UInt16 = 9, repeats: Int = 3) async throws(WakeError) {
        try await send(to: mac, broadcast: broadcast, port: port, repeats: repeats, through: SocketBroadcaster(), gap: gap)
    }

    static func send(
        to mac: MACAddress,
        broadcast: IPv4Address,
        port: UInt16,
        repeats: Int,
        through sender: any BroadcastSending,
        gap: Duration
    ) async throws(WakeError) {
        let packet = magicPacket(for: mac)
        for copy in 0..<max(1, repeats) {
            if copy > 0 {
                do { try await Task.sleep(for: gap) } catch { throw .cancelled }
            }
            guard !Task.isCancelled else { throw .cancelled }
            try sender.broadcast(packet, to: broadcast, port: port)
        }
    }

    /// Pings `address` until it answers, and tells how long that took from the moment of the
    /// call. Nil when it did not answer within `timeout`, when the task is cancelled, or when
    /// the system does not allow pinging at all.
    ///
    /// - Parameter pollInterval: The time between two pings.
    public static func waitUntilAwake(_ address: IPv4Address, timeout: Duration, pollInterval: Duration = .seconds(1)) async -> Duration? {
        await waitUntilAwake(address, timeout: timeout, pollInterval: pollInterval, pinger: Pinger())
    }

    static func waitUntilAwake(_ address: IPv4Address, timeout: Duration, pollInterval: Duration, pinger: Pinger) async -> Duration? {
        let started = ContinuousClock.now
        // A device that is still starting up can be slow to answer: each ping gets at least a
        // second, also when the pings follow each other faster than that.
        let options = PingOptions(interval: pollInterval, timeout: max(pollInterval, .seconds(1)))
        return await withTaskGroup(of: Duration?.self) { group in
            group.addTask {
                for await event in pinger.ping(address, options: options) {
                    switch event {
                    case .reply: return started.duration(to: .now)
                    case .failed: return nil
                    case .timeout, .finished: continue
                    }
                }
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            // Whichever ends first decides: the answer, or the end of the patience. Cancelling
            // the other one ends the ping and closes its socket.
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}
