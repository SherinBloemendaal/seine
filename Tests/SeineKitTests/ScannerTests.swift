import Foundation
import Synchronization
import Testing
@testable import SeineKit

/// The fake network most scanner tests run against: `10.0.0.0/28`, fourteen addresses.
///
/// - `.1` the gateway: answers ping, in the ARP table, a known vendor, ports 80 and 443 open.
/// - `.2` this Mac, which announces screen sharing (resolved to the loopback address).
/// - `.5` a NAS: answers ping, in the ARP table, has a DNS name and announces SMB.
/// - `.9` a TV that ignores ping: only an ARP entry, which shows up late, with a private
///   address, and an AirPlay announcement.
/// - `.12` an address the kernel is still asking for (incomplete entry): not a device.
/// - `.13` only announced over Bonjour, never seen: not a device.
enum Home {
    static let subnet = Subnet(address: IPv4Address(10, 0, 0, 0), prefixLength: 28)
    static let gateway = IPv4Address(10, 0, 0, 1)
    static let mac = IPv4Address(10, 0, 0, 2)
    static let nas = IPv4Address(10, 0, 0, 5)
    static let tv = IPv4Address(10, 0, 0, 9)

    static let gatewayMAC = MACAddress(bytes: [0xA4, 0x83, 0xE7, 0, 0, 1])
    static let ownMAC = MACAddress(bytes: [0x3C, 0x22, 0xFB, 0, 0, 2])
    static let nasMAC = MACAddress(bytes: [0x00, 0x11, 0x32, 0, 0, 5])
    static let tvMAC = MACAddress(bytes: [0xDA, 0xA1, 0x19, 0, 0, 9])

    static let smb = BonjourService(type: "_smb._tcp", name: "NAS")
    static let airplay = BonjourService(type: "_airplay._tcp", name: "Woonkamer")
    static let screenSharing = BonjourService(type: "_rfb._tcp", name: "This Mac")

    static func network(portDelay: Duration = .zero, hostnameDelay: Duration = .zero) throws -> FakeNetwork {
        let subnet = try #require(Self.subnet)
        let early = [
            ARPEntry(address: gateway, mac: gatewayMAC, interfaceIndex: 4),
            ARPEntry(address: nas, mac: nasMAC, interfaceIndex: 4),
            ARPEntry(address: IPv4Address(10, 0, 0, 12), mac: nil, interfaceIndex: 4),
            // The broadcast address, a multicast group and a neighbour on another network.
            ARPEntry(address: IPv4Address(10, 0, 0, 15), mac: MACAddress(bytes: [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]), interfaceIndex: 4),
            ARPEntry(address: IPv4Address(224, 0, 0, 251), mac: MACAddress(bytes: [0x01, 0x00, 0x5E, 0, 0, 0xFB]), interfaceIndex: 4),
            ARPEntry(address: IPv4Address(10, 0, 1, 7), mac: MACAddress(bytes: [2, 0, 0, 0, 0, 7]), interfaceIndex: 5),
        ]
        let late = early + [ARPEntry(address: tv, mac: tvMAC, interfaceIndex: 4)]
        var network = FakeNetwork()
        network.interfaces = FakeInterfaces(list: [
            NetworkInterface(name: "en0", address: mac, netmask: subnet.netmask, subnet: subnet, macAddress: ownMAC, gateway: gateway),
        ])
        network.socket = FakePingSocket(responders: [gateway, mac, nas])
        network.neighbours = FakeNeighbours(tables: [early, early, late])
        network.hostnames = FakeHostnames(names: [nas: "nas.lan"], delay: hostnameDelay)
        network.bonjour = FakeBonjour([
            BonjourSighting(address: nas, service: smb, hostname: "nas.local"),
            BonjourSighting(address: tv, service: airplay, hostname: "tv.local"),
            BonjourSighting(address: IPv4Address(10, 0, 0, 13), service: airplay, hostname: "ghost.local"),
            BonjourSighting(address: IPv4Address(192, 168, 9, 9), service: airplay, hostname: "elsewhere.local"),
            // This Mac's own service, which resolves to the loopback address.
            BonjourSighting(address: IPv4Address(127, 0, 0, 1), service: screenSharing, hostname: "this-mac.local"),
        ])
        network.ports = FakePorts(open: [gateway: [80, 443], IPv4Address(10, 0, 0, 13): [22]], delay: portDelay)
        network.vendors = VendorTable(text: "A483E7\tRouterworks\n001132\tStorage Co")
        return network
    }
}

/// What a scan reported, taken apart.
struct Report {
    var events: [ScanEvent]

    var found: [Device] {
        events.compactMap { if case let .deviceFound(device) = $0 { device } else { nil } }
    }

    var updated: [Device] {
        events.compactMap { if case let .deviceUpdated(device) = $0 { device } else { nil } }
    }

    /// Every device as it was last reported.
    var devices: [IPv4Address: Device] {
        var latest: [IPv4Address: Device] = [:]
        for device in found + updated { latest[device.address] = device }
        return latest
    }

    var progress: [(done: Int, total: Int)] {
        events.compactMap { if case let .progress(done, total) = $0 { (done, total) } else { nil } }
    }

    var summary: ScanSummary? {
        if case let .finished(summary) = events.last { summary } else { nil }
    }

    var failure: ScanError? {
        if case let .failed(error) = events.last { error } else { nil }
    }
}

func collect(_ stream: AsyncStream<ScanEvent>) async -> Report {
    var events: [ScanEvent] = []
    for await event in stream { events.append(event) }
    return Report(events: events)
}

@Suite("A whole scan against a fake network")
struct ScannerTests {
    @Test("finds what answers ping or has an ARP entry, and enriches each device")
    func fullScan() async throws {
        let network = try Home.network()
        let subnet = try #require(Home.subnet)
        let scanner = network.scanner
        let report = await collect(scanner.scan(subnet, options: FakeNetwork.quickOptions))

        // The frame of the stream: started first, finished last, nothing after.
        guard case .started(totalHosts: 14) = report.events.first else {
            Issue.record("the first event is \(String(describing: report.events.first))")
            return
        }
        let summary = try #require(report.summary)
        #expect(summary.subnet == subnet)
        #expect(summary.hostsScanned == 14)
        #expect(summary.devicesFound == 4)
        #expect(summary.usedPing)
        #expect(summary.usedARP)
        #expect(summary.duration > .zero)
        #expect(report.events.count { if case .finished = $0 { true } else { false } } == 1)
        #expect(report.failure == nil)

        // Each device is found exactly once, and updated only after it was found.
        #expect(report.found.map(\.address).sorted() == [Home.gateway, Home.mac, Home.nas, Home.tv])
        var seen: Set<IPv4Address> = []
        for event in report.events {
            if case let .deviceFound(device) = event { #expect(seen.insert(device.address).inserted) }
            if case let .deviceUpdated(device) = event { #expect(seen.contains(device.address)) }
        }

        // Progress only goes up and ends at the total.
        #expect(report.progress.map(\.done) == report.progress.map(\.done).sorted())
        #expect(report.progress.allSatisfy { $0.total == 14 })
        #expect(report.progress.last?.done == 14)

        let devices = report.devices
        let gateway = try #require(devices[Home.gateway])
        #expect(gateway.isGateway)
        #expect(!gateway.isThisMac)
        #expect(gateway.mac == Home.gatewayMAC)
        #expect(gateway.vendor == .named("Routerworks"))
        #expect(gateway.openPorts == [PortService(port: 80, name: "http"), PortService(port: 443, name: "https")])
        #expect(gateway.roundTripTime != nil)
        #expect(gateway.hostname == nil)

        let mac = try #require(devices[Home.mac])
        #expect(mac.isThisMac)
        #expect(!mac.isGateway)
        #expect(mac.mac == Home.ownMAC)
        #expect(mac.roundTripTime != nil)
        #expect(mac.services == [Home.screenSharing])
        #expect(mac.hostname == "this-mac.local")

        let nas = try #require(devices[Home.nas])
        #expect(nas.hostname == "nas.lan")
        #expect(nas.services == [Home.smb])
        #expect(nas.vendor == .named("Storage Co"))
        #expect(nas.openPorts.isEmpty)
        #expect(nas.firstSeen <= nas.lastSeen)

        // The TV never answered ping: found through the ARP table alone.
        let tv = try #require(devices[Home.tv])
        #expect(tv.roundTripTime == nil)
        #expect(tv.mac == Home.tvMAC)
        #expect(tv.vendor == .privateAddress)
        #expect(tv.services == [Home.airplay])
        #expect(tv.hostname == "tv.local")
        #expect(tv.openPorts.isEmpty)

        // The engine did what it says: every host pinged and solicited, the table read a few
        // times, every found device looked up and port-scanned, within the bounds.
        let socket = try #require(network.socket)
        #expect(Set(socket.sent.map(\.address)) == Set(try subnet.hosts()))
        #expect(network.neighbours.solicited == (try subnet.hosts()))
        #expect(network.neighbours.reads == 5)
        #expect(network.hostnames.inFlight.total == 4)
        #expect(network.ports.inFlight.total == 4 * PortService.common.count)
        #expect(network.ports.inFlight.peak <= 8 * 8)
        #expect(network.ports.peakPerDevice <= 8)

        // And cleaned up after itself.
        #expect(socket.isClosed)
        #expect(await eventually { network.bonjour.isClosed })
        #expect(network.bonjour.browseCount == 1)
        #expect(await eventually { scanner.activeScanCount == 0 })
        #expect(network.ports.inFlight.now == 0)
        #expect(network.hostnames.inFlight.now == 0)
    }

    @Test("the bounds on concurrent work hold")
    func bounds() async throws {
        let network = try Home.network(portDelay: .milliseconds(15), hostnameDelay: .milliseconds(15))
        var options = FakeNetwork.quickOptions
        options.concurrentPortScans = 2
        options.concurrentPortsPerDevice = 3
        options.concurrentHostnameLookups = 1
        let report = await collect(network.scanner.scan(try #require(Home.subnet), options: options))
        #expect(report.summary?.devicesFound == 4)
        #expect(network.ports.inFlight.total == 4 * PortService.common.count)
        #expect(network.ports.peakPerDevice == 3)
        #expect(network.ports.inFlight.peak <= 6)
        #expect(network.ports.inFlight.peak > 3)
        #expect(network.hostnames.inFlight.peak == 1)
        #expect(report.devices[Home.gateway]?.openPorts.map(\.port) == [80, 443])
        #expect(report.devices[Home.nas]?.hostname == "nas.lan")
    }

    @Test("enrichment that is switched off does not run")
    func withoutEnrichment() async throws {
        let network = try Home.network()
        var options = FakeNetwork.quickOptions
        options.resolvesHostnames = false
        options.browsesBonjour = false
        options.ports = []
        let report = await collect(network.scanner.scan(try #require(Home.subnet), options: options))
        #expect(report.summary?.devicesFound == 4)
        #expect(network.hostnames.inFlight.total == 0)
        #expect(network.ports.inFlight.total == 0)
        #expect(network.bonjour.browseCount == 0)
        #expect(report.devices.values.allSatisfy { $0.hostname == nil && $0.services.isEmpty && $0.openPorts.isEmpty })
        // The MAC address and the vendor come from discovery itself and are still there.
        #expect(report.devices[Home.gateway]?.vendor == .named("Routerworks"))
    }

    @Test("custom ports are scanned and reported with their names")
    func customPorts() async throws {
        let network = try Home.network()
        var options = FakeNetwork.quickOptions
        options.ports = [PortService(port: 443), PortService(port: 9999, name: "custom")]
        let report = await collect(network.scanner.scan(try #require(Home.subnet), options: options))
        #expect(report.devices[Home.gateway]?.openPorts == [PortService(port: 443, name: "https")])
        #expect(network.ports.inFlight.total == 8)
    }

    @Test("without a ping socket the ARP table alone finds the devices")
    func withoutPing() async throws {
        var network = try Home.network()
        network.socket = nil
        let report = await collect(network.scanner.scan(try #require(Home.subnet), options: FakeNetwork.quickOptions))
        let summary = try #require(report.summary)
        #expect(!summary.usedPing)
        #expect(summary.usedARP)
        #expect(Set(report.devices.keys) == [Home.gateway, Home.mac, Home.nas, Home.tv])
        #expect(report.devices.values.allSatisfy { $0.roundTripTime == nil })
        #expect(report.progress.last?.done == 14)
    }

    @Test("without the ARP table ping alone finds the devices that answer")
    func withoutARP() async throws {
        var network = try Home.network()
        network.neighbours = FakeNeighbours(fails: true)
        let report = await collect(network.scanner.scan(try #require(Home.subnet), options: FakeNetwork.quickOptions))
        let summary = try #require(report.summary)
        #expect(summary.usedPing)
        #expect(!summary.usedARP)
        #expect(Set(report.devices.keys) == [Home.gateway, Home.mac, Home.nas])
        #expect(report.devices[Home.gateway]?.mac == nil)
        #expect(report.devices[Home.mac]?.mac == Home.ownMAC)
        #expect(network.neighbours.solicited.isEmpty)
    }

    @Test("with neither, the scan fails and says so")
    func withoutDiscovery() async throws {
        var network = try Home.network()
        network.socket = nil
        network.neighbours = FakeNeighbours(fails: true)
        let scanner = network.scanner
        let report = await collect(scanner.scan(try #require(Home.subnet), options: FakeNetwork.quickOptions))
        #expect(report.events.count == 1)
        #expect(report.failure == .discoveryUnavailable)
        #expect(await eventually { scanner.activeScanCount == 0 })
    }

    @Test("a subnet that is too large fails before anything is sent")
    func tooLarge() async throws {
        let network = try Home.network()
        let report = await collect(network.scanner.scan(try #require(Subnet("10.0.0.0/8")), options: FakeNetwork.quickOptions))
        #expect(report.events.count == 1)
        #expect(report.failure == .tooManyHosts(count: 16_777_214, limit: 65_534))
        #expect(network.socket?.sent.isEmpty == true)
        #expect(network.neighbours.reads == 0)

        var options = FakeNetwork.quickOptions
        options.maximumHosts = 13
        let small = await collect(network.scanner.scan(try #require(Home.subnet), options: options))
        #expect(small.failure == .tooManyHosts(count: 14, limit: 13))
    }

    @Test("a Mac whose interfaces cannot be read still scans, without marking itself or the gateway")
    func withoutInterfaces() async throws {
        var network = try Home.network()
        network.interfaces = FakeInterfaces(fails: true)
        let report = await collect(network.scanner.scan(try #require(Home.subnet), options: FakeNetwork.quickOptions))
        #expect(report.summary?.devicesFound == 4)
        #expect(report.devices.values.allSatisfy { !$0.isGateway && !$0.isThisMac })
    }

    @Test("an empty network finishes with nothing found")
    func emptyNetwork() async throws {
        let network = FakeNetwork()
        let report = await collect(network.scanner.scan(try #require(Home.subnet), options: FakeNetwork.quickOptions))
        #expect(report.summary?.devicesFound == 0)
        #expect(report.found.isEmpty)
        #expect(report.progress.last?.done == 14)
    }

    @Test("updates of one device are folded together")
    func coalesced() async throws {
        // Every port of the gateway is open and the probes trickle in over a while.
        var network = try Home.network()
        network.ports = FakePorts(open: [Home.gateway: Set(PortService.common.map(\.port))], delay: .milliseconds(10))
        var options = FakeNetwork.quickOptions
        options.updateInterval = .milliseconds(150)
        options.concurrentPortsPerDevice = 1
        let started = ContinuousClock.now
        let report = await collect(network.scanner.scan(try #require(Home.subnet), options: options))
        let elapsed = started.duration(to: .now)

        #expect(report.devices[Home.gateway]?.openPorts.count == PortService.common.count)
        let updates = report.updated.count { $0.address == Home.gateway }
        // At most one per interval, plus the one that closes the scan. Far fewer than the
        // dozens of single findings.
        #expect(updates >= 1)
        #expect(updates <= Int(elapsed / .milliseconds(150)) + 1)
        #expect(updates < PortService.common.count / 2)
    }

    @Test("two scans at the same time do not get in each other's way")
    func parallelScans() async throws {
        let first = try Home.network()
        let second = try Home.network()
        let subnet = try #require(Home.subnet)
        async let one = collect(first.scanner.scan(subnet, options: FakeNetwork.quickOptions))
        async let two = collect(second.scanner.scan(subnet, options: FakeNetwork.quickOptions))
        #expect(await one.summary?.devicesFound == 4)
        #expect(await two.summary?.devicesFound == 4)
    }
}

@Suite("Cancelling a scan")
struct ScanCancellationTests {
    /// A network where nothing would end by itself for a minute: silent hosts wait out a long
    /// ping timeout, and every port probe and name lookup hangs.
    func slowScan() throws -> (network: FakeNetwork, options: ScanOptions) {
        let network = try Home.network(portDelay: .seconds(60), hostnameDelay: .seconds(60))
        var options = FakeNetwork.quickOptions
        options.pingTimeout = .seconds(60)
        options.arpPollInterval = .seconds(20)
        return (network, options)
    }

    @Test("cancelling the reader ends the stream promptly and leaves nothing running")
    func cancelMidScan() async throws {
        let (network, options) = try slowScan()
        let subnet = try #require(Home.subnet)
        let scanner = network.scanner
        let reader = Task {
            var events: [ScanEvent] = []
            for await event in scanner.scan(subnet, options: options) { events.append(event) }
            return Report(events: events)
        }

        // Let the scan get going: devices found, probes and lookups under way.
        #expect(await eventually { network.ports.inFlight.now > 0 && network.hostnames.inFlight.now > 0 })
        #expect(scanner.activeScanCount == 1)
        #expect(network.socket?.isClosed == false)

        let cancelled = ContinuousClock.now
        reader.cancel()
        let report = await reader.value
        #expect(cancelled.duration(to: .now) < .seconds(2))

        // Devices were reported before the cancellation, and the scan did not claim to finish.
        #expect(!report.found.isEmpty)
        #expect(report.summary == nil)
        #expect(report.failure == nil)

        // Nothing is left: no task, no probe, no lookup, no socket, no browser.
        #expect(await eventually { scanner.activeScanCount == 0 })
        #expect(cancelled.duration(to: .now) < .seconds(3))
        #expect(network.ports.inFlight.now == 0)
        #expect(network.hostnames.inFlight.now == 0)
        #expect(network.socket?.isClosed == true)
        #expect(network.bonjour.isClosed)

        // And nothing starts again afterwards.
        let probes = network.ports.inFlight.total
        let pings = network.socket?.sent.count
        try await Task.sleep(for: .milliseconds(150))
        #expect(network.ports.inFlight.total == probes)
        #expect(network.socket?.sent.count == pings)
    }

    @Test("dropping the stream without reading it to the end stops the scan too")
    func dropStream() async throws {
        let (network, options) = try slowScan()
        let scanner = network.scanner
        do {
            let stream = scanner.scan(try #require(Home.subnet), options: options)
            for await event in stream {
                if case .deviceFound = event { break }
            }
        }
        #expect(await eventually { scanner.activeScanCount == 0 })
        #expect(network.socket?.isClosed == true)
        #expect(await eventually { network.bonjour.isClosed })
        #expect(await eventually { network.ports.inFlight.now == 0 && network.hostnames.inFlight.now == 0 })
    }

    @Test("cancelling before the first event is harmless")
    func cancelAtOnce() async throws {
        let (network, options) = try slowScan()
        let subnet = try #require(Home.subnet)
        let scanner = network.scanner
        let reader = Task { await collect(scanner.scan(subnet, options: options)) }
        reader.cancel()
        let report = await reader.value
        #expect(report.summary == nil)
        #expect(await eventually { scanner.activeScanCount == 0 })
        #expect(await eventually { network.socket?.isClosed != false })
    }
}
