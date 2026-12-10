import Darwin

/// The kernel's table of neighbours on the local network (the ARP table). It gives the MAC
/// address of every device the Mac has spoken to, including devices that ignore ping.
/// A protocol so the scanner can be tested against a network that does not exist.
protocol NeighbourTable: Sendable {
    /// Makes the kernel ask who has each address. Returns once all questions are on their way;
    /// the answers arrive in the table over the next moments.
    func solicit(_ hosts: [IPv4Address]) async

    /// The table as it is now, incomplete entries included.
    func entries() async throws -> [ARPEntry]
}

/// The real table. Reading it needs no special rights.
struct SystemNeighbours: NeighbourTable {
    /// A high port that nothing listens on. What matters is not the datagram, which the device
    /// throws away, but that the kernel has to resolve the address before it can send it.
    static let closedPort: UInt16 = 40_999

    /// Sends one tiny UDP datagram to every host. The kernel cannot deliver it without knowing
    /// the MAC address, so it sends an ARP request first, and the answer lands in the table.
    func solicit(_ hosts: [IPv4Address]) async {
        guard case let .success(descriptor) = Sockets.open(type: SOCK_DGRAM, protocol: IPPROTO_UDP) else { return }
        defer { close(descriptor) }
        let datagram: [UInt8] = [0]
        var sent = 0
        for host in hosts {
            // The socket never blocks; a datagram the kernel has no room for is simply dropped.
            _ = Sockets.withAddress(host, port: Self.closedPort) { address, length in
                sendto(descriptor, datagram, datagram.count, 0, address, length)
            }
            sent += 1
            // A short pause every few dozen, so a large subnet does not flood the network with
            // ARP requests in one burst.
            if sent.isMultiple(of: 64) {
                do { try await Task.sleep(for: .milliseconds(10)) } catch { return }
            }
        }
    }

    func entries() async throws -> [ARPEntry] {
        let read = await runBlocking(on: BlockingWork.queue) { RouteSysctl.dump(flags: RTF_LLINFO) }
        guard let read else { throw CancellationError() }
        return RouteTables.neighbours(in: try read.get())
    }
}
