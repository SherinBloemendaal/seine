import Darwin
import Foundation
import Synchronization
import Testing
@testable import SeineKit

/// What this environment allows. A sandbox or a build machine may forbid sockets or the route
/// sysctl; the tests that need them are then skipped, not failed.
enum Environment {
    static let allowsPing: Bool = {
        guard let socket = try? ICMPSocket() else { return false }
        socket.close()
        return true
    }()

    static let allowsRouteTable: Bool = {
        if case .success = RouteSysctl.dump(flags: RTF_LLINFO) { true } else { false }
    }()

    static let allowsListening: Bool = {
        guard let listener = Listener() else { return false }
        listener.close()
        return true
    }()
}

/// A TCP socket that listens on a free port of the loopback address.
struct Listener {
    let descriptor: Int32
    let port: UInt16

    init?() {
        let descriptor = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard descriptor >= 0 else { return nil }
        let bound = Sockets.withAddress(IPv4Address(127, 0, 0, 1), port: 0) { bind(descriptor, $0, $1) }
        var name = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &name) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
        }
        guard bound == 0, named == 0, listen(descriptor, 8) == 0 else {
            Darwin.close(descriptor)
            return nil
        }
        self.descriptor = descriptor
        port = UInt16(bigEndian: name.sin_port)
    }

    func close() {
        Darwin.close(descriptor)
    }
}

@Suite("Against the real system")
struct IntegrationTests {
    static let loopback = IPv4Address(127, 0, 0, 1)

    @Test("this Mac answers a real ping on the loopback address", .enabled(if: Environment.allowsPing, "this environment forbids ICMP sockets"))
    func pingLoopback() async throws {
        let socket = try ICMPSocket()
        defer { socket.close() }
        let outcomes = Mutex<[PingOutcome]>([])
        let sweep = PingSweep(hosts: [Self.loopback], socket: socket, timeout: .seconds(2), retries: 1, packetsPerSecond: 50)
        await sweep.run { outcome in outcomes.withLock { $0.append(outcome) } }
        let all = outcomes.withLock { $0 }
        #expect(all.count == 1)
        guard case let .reply(address, roundTrip) = all.first else {
            Issue.record("no reply from the loopback address: \(all)")
            return
        }
        #expect(address == Self.loopback)
        #expect(roundTrip >= .zero && roundTrip < .seconds(2))
    }

    @Test("a closed ping socket ends its stream and ignores further sends", .enabled(if: Environment.allowsPing, "this environment forbids ICMP sockets"))
    func closingThePingSocket() async throws {
        let socket = try ICMPSocket()
        socket.close()
        socket.close()
        socket.send(ICMPEcho.request(identifier: 1, sequence: 1), to: Self.loopback)
        var received = 0
        for await _ in socket.incoming { received += 1 }
        #expect(received == 0)
    }

    @Test("the real ARP table is read", .enabled(if: Environment.allowsRouteTable, "this environment forbids reading the routing table"))
    func arpTable() async throws {
        let entries = try await SystemNeighbours().entries()
        // What is in it depends on the network. Whatever is there has to make sense.
        for entry in entries {
            #expect(entry.interfaceIndex > 0)
            if let mac = entry.mac { #expect(mac.bytes.count == 6) }
        }
        #expect(Set(entries.map(\.address)).count <= entries.count)
    }

    @Test("the real interface list is read", .enabled(if: Environment.allowsRouteTable, "this environment forbids reading the routing table"))
    func interfaces() async throws {
        let interfaces = try await LocalNetwork.interfaces()
        // A Mac without any network has none, which is fine. With one, the list has to agree
        // with what the system itself reports (where `ifconfig` may be run at all).
        let reported = Self.systemAddresses()
        if !reported.isEmpty { #expect(Set(interfaces.map(\.address.description)) == reported) }
        for interface in interfaces {
            #expect(!interface.name.isEmpty)
            #expect(interface.subnet.contains(interface.address))
            #expect(interface.subnet.netmask == interface.netmask)
            #expect(interface.address != Self.loopback)
            if let gateway = interface.gateway { #expect(gateway != interface.address) }
        }
        #expect(Set(interfaces.map(\.id)).count == interfaces.count)
        #expect(interfaces.map(\.name) == interfaces.map(\.name).sorted())
    }

    /// The IPv4 addresses `ifconfig` lists for interfaces that are up and running, loopback
    /// and point-to-point links left out: a second opinion from outside the code under test.
    static func systemAddresses() -> Set<String> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/sbin/ifconfig")
        let pipe = Pipe()
        process.standardOutput = pipe
        guard (try? process.run()) != nil else { return [] }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        var addresses: Set<String> = []
        var counts = false
        for line in output.split(separator: "\n") {
            if !line.hasPrefix("\t") {
                let flags = line.split(separator: "<").dropFirst().first?.split(separator: ">").first?.split(separator: ",") ?? []
                counts = flags.contains("UP") && flags.contains("RUNNING") && !flags.contains("LOOPBACK") && !flags.contains("POINTOPOINT")
            } else if counts, line.hasPrefix("\tinet ") {
                if let address = line.split(separator: " ").dropFirst().first { addresses.insert(String(address)) }
            }
        }
        return addresses
    }

    @Test("soliciting neighbours sends without blocking or failing", .enabled(if: Environment.allowsRouteTable, "this environment forbids reading the routing table"))
    func solicit() async {
        // Loopback only: nothing leaves this Mac.
        await SystemNeighbours().solicit([Self.loopback])
    }

    @Test("a real port probe tells an open port from a closed one", .enabled(if: Environment.allowsListening, "this environment forbids listening sockets"))
    func portProbe() async throws {
        let listener = try #require(Listener())
        let prober = SocketPortProber()
        #expect(await prober.isOpen(Self.loopback, port: listener.port, timeout: .seconds(2)))
        listener.close()
        #expect(await !prober.isOpen(Self.loopback, port: listener.port, timeout: .seconds(2)))
    }

    @Test("a cancelled port probe answers at once")
    func cancelledProbe() async {
        // An address from the range reserved for documentation: nothing answers there, so the
        // probe would wait for its whole timeout.
        let task = Task { await SocketPortProber().isOpen(IPv4Address(192, 0, 2, 1), port: 9, timeout: .seconds(30)) }
        try? await Task.sleep(for: .milliseconds(50))
        let cancelled = ContinuousClock.now
        task.cancel()
        #expect(await !task.value)
        #expect(cancelled.duration(to: .now) < .seconds(2))
    }

    @Test("reverse DNS gives up after its timeout, and the loopback address is localhost")
    func reverseDNS() async {
        let started = ContinuousClock.now
        _ = await ReverseDNS().hostname(of: IPv4Address(192, 0, 2, 1), timeout: .milliseconds(300))
        #expect(started.duration(to: .now) < .seconds(2))
        // Where the resolver is out of reach there is no name at all, which is a valid answer.
        let name = await ReverseDNS().hostname(of: Self.loopback, timeout: .seconds(5))
        #expect(name == nil || name == "localhost")
        #expect(Hostname.cleaned("nas.local.") == "nas.local")
        #expect(Hostname.cleaned("nas") == "nas")
        #expect(Hostname.cleaned(".") == nil)
        #expect(Hostname.cleaned("") == nil)
    }

    @Test("a whole real scan of the loopback address finds this Mac and cleans up", .enabled(if: Environment.allowsPing, "this environment forbids ICMP sockets"))
    func scanLoopback() async throws {
        let listener = Listener()
        defer { listener?.close() }
        var options = ScanOptions()
        options.arpPolls = 1
        options.arpPollInterval = .milliseconds(100)
        options.ports = listener.map { [PortService(port: $0.port, name: "test")] } ?? []
        let scanner = SeineKit.Scanner()
        let report = await collect(scanner.scan(try #require(Subnet("127.0.0.1/32")), options: options))
        let summary = try #require(report.summary)
        #expect(summary.hostsScanned == 1)
        #expect(summary.devicesFound == 1)
        #expect(summary.usedPing)
        let device = try #require(report.devices[Self.loopback])
        #expect(device.roundTripTime != nil)
        #expect(device.hostname == nil || device.hostname == "localhost")
        if let listener { #expect(device.openPorts.map(\.port) == [listener.port]) }
        #expect(await eventually { scanner.activeScanCount == 0 })
    }
}

@Suite("Bridging blocking calls")
struct BlockingTests {
    @Test("a value given before anyone waits is kept, and only the first value counts")
    func oneShot() async {
        let early = OneShot<Int>()
        early.fulfil(1)
        early.fulfil(2)
        #expect(await early.value() == 1)

        let late = OneShot<Int>()
        Task {
            try? await Task.sleep(for: .milliseconds(20))
            late.fulfil(7)
            late.fulfil(8)
        }
        #expect(await late.value() == 7)
    }

    @Test("a blocking call returns its value, or nothing after the timeout or a cancellation")
    func runBlockingCall() async {
        #expect(await runBlocking(on: BlockingWork.queue) { 42 } == 42)

        let started = ContinuousClock.now
        let slow = await runBlocking(on: BlockingWork.queue, timeout: .milliseconds(50)) {
            Thread.sleep(forTimeInterval: 0.5)
            return 1
        }
        #expect(slow == nil)
        #expect(started.duration(to: .now) < .milliseconds(400))

        let task = Task { await runBlocking(on: BlockingWork.queue) { Thread.sleep(forTimeInterval: 0.5); return 1 } }
        try? await Task.sleep(for: .milliseconds(20))
        let cancelled = ContinuousClock.now
        task.cancel()
        #expect(await task.value == nil)
        #expect(cancelled.duration(to: .now) < .milliseconds(400))
    }

    @Test("durations become dispatch intervals to the nanosecond")
    func intervals() {
        #expect(Duration.milliseconds(250).dispatchInterval == .nanoseconds(250_000_000))
        #expect(Duration.seconds(2).dispatchInterval == .nanoseconds(2_000_000_000))
        #expect(Duration.nanoseconds(1).dispatchInterval == .nanoseconds(1))
        #expect(Duration.milliseconds(-5).dispatchInterval == .nanoseconds(0))
        #expect(Duration.seconds(Int64.max).dispatchInterval == .never)
    }

    @Test("work over a stream runs with at most the given number at once, and all of it runs")
    func bounded() async {
        let inFlight = InFlight()
        let (stream, feed) = AsyncStream.makeStream(of: Int.self)
        for number in 1...40 { feed.yield(number) }
        feed.finish()
        await forEachConcurrently(stream, limit: 4) { _ in
            await inFlight.track { try? await Task.sleep(for: .milliseconds(5)) }
        }
        #expect(inFlight.total == 40)
        #expect(inFlight.peak <= 4)
        #expect(inFlight.peak > 1)
        #expect(inFlight.now == 0)

        let list = InFlight()
        await forEachConcurrently(Array(1...25), limit: 0) { _ in
            await list.track { try? await Task.sleep(for: .milliseconds(1)) }
        }
        #expect(list.total == 25)
        #expect(list.peak == 1)
    }
}
