import Darwin
import Foundation
import Synchronization
@testable import SeineKit

/// Waits until `condition` holds, checking every few milliseconds. False when it never did.
func eventually(within limit: Duration = .seconds(3), _ condition: @Sendable () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + limit
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await condition()
}

struct FakeInterfaces: InterfaceReading {
    var list: [NetworkInterface] = []
    var fails = false

    func interfaces() async throws -> [NetworkInterface] {
        if fails { throw SystemReadError.failed(code: EPERM) }
        return list
    }
}

/// A ping socket on a network that answers from memory.
final class FakePingSocket: PingSocket {
    struct Sent: Equatable {
        var address: IPv4Address
        var sequence: UInt16
    }

    private struct State {
        var sent: [Sent] = []
        var isClosed = false
    }

    let incoming: AsyncStream<PingDatagram>
    private let continuation: AsyncStream<PingDatagram>.Continuation
    private let state = Mutex(State())
    private let responders: Set<IPv4Address>
    /// The hosts that ignore this many requests before they answer.
    private let deaf: [IPv4Address: Int]
    private let wrapsInIPHeader: Bool

    init(responders: Set<IPv4Address>, deaf: [IPv4Address: Int] = [:], wrapsInIPHeader: Bool = true) {
        (incoming, continuation) = AsyncStream.makeStream(of: PingDatagram.self)
        self.responders = responders
        self.deaf = deaf
        self.wrapsInIPHeader = wrapsInIPHeader
    }

    var sent: [Sent] { state.withLock { $0.sent } }
    var isClosed: Bool { state.withLock { $0.isClosed } }

    func send(_ packet: [UInt8], to address: IPv4Address) {
        let sequence = UInt16(packet[6]) << 8 | UInt16(packet[7])
        let earlier = state.withLock { state in
            defer { state.sent.append(Sent(address: address, sequence: sequence)) }
            return state.sent.count { $0.address == address }
        }
        guard responders.contains(address), earlier >= deaf[address, default: 0] else { return }
        let reply = echoReply(to: packet)
        continuation.yield(PingDatagram(bytes: wrapsInIPHeader ? wrappedInIPHeader(reply) : reply, source: address, receivedAt: .now))
    }

    func close() {
        state.withLock { $0.isClosed = true }
        continuation.finish()
    }
}

struct FakePingSockets: PingSocketProviding {
    /// Nil stands for an environment that forbids the socket.
    var socket: FakePingSocket?

    func open() throws(SocketError) -> any PingSocket {
        guard let socket else { throw SocketError(code: EPERM) }
        return socket
    }
}

/// An ARP table that fills over time: each read shows the next list, the last one for good.
final class FakeNeighbours: NeighbourTable {
    private struct State {
        var reads = 0
        var solicited: [IPv4Address] = []
    }

    private let tables: [[ARPEntry]]
    private let fails: Bool
    private let state = Mutex(State())

    init(tables: [[ARPEntry]] = [[]], fails: Bool = false) {
        self.tables = tables
        self.fails = fails
    }

    var reads: Int { state.withLock { $0.reads } }
    var solicited: [IPv4Address] { state.withLock { $0.solicited } }

    func solicit(_ hosts: [IPv4Address]) async {
        state.withLock { $0.solicited += hosts }
    }

    func entries() async throws -> [ARPEntry] {
        if fails { throw SystemReadError.failed(code: EPERM) }
        let read = state.withLock { state in
            defer { state.reads += 1 }
            return state.reads
        }
        return tables[min(read, tables.count - 1)]
    }
}

/// Counts how many calls are under way, so a test can see the bound hold and the count
/// return to zero.
final class InFlight: Sendable {
    private struct State {
        var now = 0
        var peak = 0
        var total = 0
    }

    private let state = Mutex(State())

    var now: Int { state.withLock { $0.now } }
    var peak: Int { state.withLock { $0.peak } }
    var total: Int { state.withLock { $0.total } }

    func track<Value>(_ work: () async -> Value) async -> Value {
        state.withLock {
            $0.now += 1
            $0.total += 1
            $0.peak = max($0.peak, $0.now)
        }
        defer { state.withLock { $0.now -= 1 } }
        return await work()
    }
}

struct FakeHostnames: HostnameResolving {
    var names: [IPv4Address: String] = [:]
    /// How long every lookup takes. Ends early when the lookup is cancelled.
    var delay: Duration = .zero
    let inFlight = InFlight()

    func hostname(of address: IPv4Address, timeout: Duration) async -> String? {
        await inFlight.track {
            try? await Task.sleep(for: delay)
            return Task.isCancelled ? nil : names[address]
        }
    }
}

final class FakeBonjour: BonjourBrowsing {
    private let known: [BonjourSighting]
    private let terminations = Mutex(0)
    private let browses = Mutex(0)

    init(_ known: [BonjourSighting] = []) {
        self.known = known
    }

    /// Every browse that was started has been closed again.
    var isClosed: Bool { browses.withLock { $0 } == terminations.withLock { $0 } }
    var browseCount: Int { browses.withLock { $0 } }

    func sightings() -> AsyncStream<BonjourSighting> {
        browses.withLock { $0 += 1 }
        let (stream, continuation) = AsyncStream.makeStream(of: BonjourSighting.self)
        continuation.onTermination = { _ in self.terminations.withLock { $0 += 1 } }
        // A real browser never finishes by itself: the stream stays open after the last sighting.
        for sighting in known { continuation.yield(sighting) }
        return stream
    }
}

final class FakePorts: PortProbing {
    private let open: [IPv4Address: Set<UInt16>]
    /// How long every probe takes. Ends early when the probe is cancelled.
    private let delay: Duration
    let inFlight = InFlight()
    private let perDevice = Mutex<[IPv4Address: (now: Int, peak: Int)]>([:])

    init(open: [IPv4Address: Set<UInt16>] = [:], delay: Duration = .zero) {
        self.open = open
        self.delay = delay
    }

    /// The most probes that were under way on one device at the same time.
    var peakPerDevice: Int { perDevice.withLock { $0.values.map(\.peak).max() ?? 0 } }

    func isOpen(_ address: IPv4Address, port: UInt16, timeout: Duration) async -> Bool {
        perDevice.withLock { counts in
            var count = counts[address, default: (0, 0)]
            count.now += 1
            count.peak = max(count.peak, count.now)
            counts[address] = count
        }
        defer { perDevice.withLock { $0[address]?.now -= 1 } }
        return await inFlight.track {
            try? await Task.sleep(for: delay)
            return !Task.isCancelled && open[address, default: []].contains(port)
        }
    }
}

/// A whole fake network, with a scanner on top of it.
struct FakeNetwork {
    var interfaces = FakeInterfaces()
    var socket: FakePingSocket? = FakePingSocket(responders: [])
    var neighbours = FakeNeighbours()
    var hostnames = FakeHostnames()
    var netBIOS = FakeNetBIOS()
    var bonjour = FakeBonjour()
    var ports = FakePorts()
    var mdns = FakeMDNS()
    var upnp = FakeUPnP()
    var vendors: any VendorLookup = NoVendors()

    var scanner: SeineKit.Scanner {
        SeineKit.Scanner(environment: ScanEnvironment(
            interfaces: interfaces,
            ping: FakePingSockets(socket: socket),
            neighbours: neighbours,
            hostnames: hostnames,
            netBIOS: netBIOS,
            bonjour: bonjour,
            ports: ports,
            mdns: mdns,
            upnp: upnp,
            vendors: vendors
        ))
    }

    /// Options that keep a scan of the fake network short: nothing here needs real time to pass.
    static var quickOptions: ScanOptions {
        var options = ScanOptions()
        options.pingTimeout = .milliseconds(60)
        options.arpPollInterval = .milliseconds(20)
        options.updateInterval = .milliseconds(20)
        return options
    }
}

struct FakeMDNS: MDNSAsking {
    var identities: [IPv4Address: MDNSIdentity] = [:]

    func identity(of address: IPv4Address, timeout: Duration) async -> MDNSIdentity? {
        identities[address]
    }
}

struct FakeUPnP: UPnPSearching {
    var known: [UPnPSighting] = []

    func devices(from local: IPv4Address?, listenTime: Duration) -> AsyncStream<UPnPSighting> {
        AsyncStream { continuation in
            for sighting in known { continuation.yield(sighting) }
            continuation.finish()
        }
    }
}
