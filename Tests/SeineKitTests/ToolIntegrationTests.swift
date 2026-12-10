import Darwin
import Foundation
import Synchronization
import Testing
import dnssd
@testable import SeineKit

/// A UDP socket bound to a free port of the loopback address, to catch what is sent to it.
struct DatagramCatcher {
    let descriptor: Int32
    let port: UInt16

    init?() {
        guard case let .success(descriptor) = Sockets.open(type: SOCK_DGRAM, protocol: IPPROTO_UDP) else { return nil }
        let bound = Sockets.withAddress(IPv4Address(127, 0, 0, 1), port: 0) { bind(descriptor, $0, $1) }
        var name = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &name) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
        }
        guard bound == 0, named == 0 else {
            Darwin.close(descriptor)
            return nil
        }
        self.descriptor = descriptor
        port = UInt16(bigEndian: name.sin_port)
    }

    /// The next datagram that is waiting, without blocking. Nil when there is none.
    func next() -> [UInt8]? {
        var buffer = [UInt8](repeating: 0, count: 2048)
        let count = recv(descriptor, &buffer, buffer.count, 0)
        return count >= 0 ? Array(buffer.prefix(count)) : nil
    }

    func close() {
        Darwin.close(descriptor)
    }
}

extension Environment {
    static let allowsDatagrams: Bool = {
        guard let catcher = DatagramCatcher() else { return false }
        catcher.close()
        return true
    }()
}

extension Environment {
    /// Whether the DNS service of the system can be reached at all.
    static let allowsDNSService: Bool = {
        var connection: DNSServiceRef?
        guard DNSServiceCreateConnection(&connection) == kDNSServiceErr_NoError, let connection else { return false }
        DNSServiceRefDeallocate(connection)
        return true
    }()
}

@Suite("The tools against the real system")
struct ToolIntegrationTests {
    static let loopback = IPv4Address(127, 0, 0, 1)

    @Test("a real continuous ping of the loopback address", .enabled(if: Environment.allowsPing, "this environment forbids ICMP sockets"))
    func ping() async throws {
        let options = PingOptions(count: 3, interval: .milliseconds(20), timeout: .seconds(2), payloadSize: 32)
        let events = await all(Pinger().ping(Self.loopback, options: options))
        #expect(events.count == 4)
        for (index, event) in events.prefix(3).enumerated() {
            guard case let .reply(sequence, roundTrip, ttl, bytes) = event else {
                Issue.record("event \(index) is \(event)")
                continue
            }
            #expect(sequence == index)
            #expect(roundTrip >= .zero && roundTrip < .seconds(2))
            // macOS hands over the IP header, so the time to live is known: its own default.
            #expect(ttl == 64)
            #expect(bytes == 40)
        }
        guard case let .finished(statistics) = events.last else {
            Issue.record("the last event is \(String(describing: events.last))")
            return
        }
        #expect(statistics.sent == 3)
        #expect(statistics.received == 3)
        #expect(try #require(statistics.average) < .seconds(2))
    }

    @Test("a real port scan finds the listener the test opened, and nothing after it is closed", .enabled(if: Environment.allowsListening, "this environment forbids listening sockets"))
    func portScan() async throws {
        let listener = try #require(Listener())
        let options = PortScanOptions(timeout: .seconds(2), concurrency: 4, progressInterval: .zero)
        let events = await all(PortScanner().scan(Self.loopback, ports: .list([listener.port]), options: options))
        listener.close()
        #expect(events.prefix(3) == [.started(total: 1), .open(PortService(port: listener.port)), .progress(done: 1, total: 1)])
        guard case let .finished(open, 1, _) = events.last else {
            Issue.record("the last event is \(String(describing: events.last))")
            return
        }
        #expect(open.map(\.port) == [listener.port])

        let after = await all(PortScanner().scan(Self.loopback, ports: .list([listener.port]), options: options))
        guard case .finished(open: [], scanned: 1, _) = after.last else {
            Issue.record("the last event is \(String(describing: after.last))")
            return
        }
    }

    @Test("a real magic packet arrives byte for byte, as often as asked", .enabled(if: Environment.allowsDatagrams, "this environment forbids UDP sockets"))
    func wake() async throws {
        let catcher = try #require(DatagramCatcher())
        defer { catcher.close() }
        let mac = try #require(MACAddress("a4:83:e7:01:02:03"))
        try await WakeOnLAN.send(to: mac, broadcast: Self.loopback, port: catcher.port, repeats: 2, through: SocketBroadcaster(), gap: .milliseconds(5))
        let received = Mutex<[[UInt8]]>([])
        #expect(await eventually {
            while let datagram = catcher.next() { received.withLock { $0.append(datagram) } }
            return received.withLock { $0.count } == 2
        })
        #expect(received.withLock { $0 } == [WakeOnLAN.magicPacket(for: mac), WakeOnLAN.magicPacket(for: mac)])
    }

    @Test("this Mac is awake", .enabled(if: Environment.allowsPing, "this environment forbids ICMP sockets"))
    func awake() async throws {
        let took = try #require(await WakeOnLAN.waitUntilAwake(Self.loopback, timeout: .seconds(2), pollInterval: .milliseconds(50)))
        #expect(took >= .zero && took < .seconds(2))
    }

    @Test("a real trace to the loopback address arrives at the first hop", .enabled(if: Environment.allowsPing, "this environment forbids ICMP sockets"))
    func trace() async {
        let options = TraceOptions(maxHops: 3, probesPerHop: 2, timeout: .seconds(2), resolvesHostnames: false)
        let events = await all(Traceroute().trace(to: Self.loopback, options: options))
        #expect(events.count == 2)
        guard case let .hop(hop) = events.first else {
            Issue.record("the first event is \(String(describing: events.first))")
            return
        }
        #expect(hop.ttl == 1)
        #expect(hop.address == Self.loopback)
        #expect(hop.reachedTarget)
        #expect(hop.roundTripTimes.count == 2)
        #expect(hop.roundTripTimes.allSatisfy { $0.map { $0 >= .zero && $0 < .seconds(2) } ?? false })
        #expect(events.last == .finished(reached: true))
    }

    @Test("the real resolver knows this Mac's own name without asking anyone", .enabled(if: Environment.allowsDNSService, "this environment has no DNS service"))
    func localhost() async throws {
        // The system answers for `localhost` itself; the question never leaves the Mac.
        let answer = try await DNSLookup().query("localhost", type: .a, timeout: .seconds(2))
        #expect(answer.records.contains { $0.type == .a && $0.value == "127.0.0.1" })
        #expect(answer.duration >= .zero && answer.duration < .seconds(2))
        let six = try await DNSLookup().query("localhost", type: .aaaa, timeout: .seconds(2))
        #expect(six.records.contains { $0.type == .aaaa && $0.value == "::1" })
    }

    @Test("a real lookup that is cancelled before it starts asks nothing", .enabled(if: Environment.allowsDNSService, "this environment has no DNS service"))
    func cancelledLookup() async {
        let asking = Task { () async -> DNSError? in
            // Wait for the cancellation, so the lookup starts in a task that is already cancelled.
            while !Task.isCancelled { await Task.yield() }
            do throws(DNSError) {
                _ = try await SystemDNSService().records(for: "localhost", type: 1, timeout: .seconds(2))
                return nil
            } catch {
                return error
            }
        }
        asking.cancel()
        #expect(await asking.value == .cancelled)
    }

    @Test("the facts of the loopback interface are read from the real system")
    func loopbackFacts() async {
        let facts = await SystemInterfaceFacts().facts(forInterface: "lo0")
        #expect(facts.mtu == 16_384)
        #expect(facts.ipv6Addresses.contains("::1"))
        // Not a port the system configuration lists, and certainly not Wi-Fi.
        #expect(facts.kind != .wifi)
        #expect(facts.wifi == nil)
        #expect(facts.dhcp == nil)
        // An interface that does not exist gives nothing, without failing.
        #expect(await SystemInterfaceFacts().facts(forInterface: "seine-none9") == InterfaceFacts())
    }

    @Test("the details of a real interface come together without leaving this Mac")
    func details() async throws {
        let subnet = try #require(Subnet("127.0.0.0/8"))
        let interface = NetworkInterface(name: "lo0", address: Self.loopback, netmask: subnet.netmask, subnet: subnet, macAddress: nil, gateway: nil)
        let details = await LocalNetwork.details(for: interface)
        #expect(details.interfaceName == "lo0")
        #expect(details.address == Self.loopback)
        #expect(details.broadcast == IPv4Address(127, 255, 255, 255))
        #expect(details.mtu == 16_384)
        // Whatever the DNS settings are, every server is an address, not a name.
        for server in details.dnsServers {
            #expect(server.contains(".") || server.contains(":"))
        }
    }
}
