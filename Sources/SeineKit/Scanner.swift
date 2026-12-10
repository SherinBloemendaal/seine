import Foundation
import Synchronization

/// The parts of the system a scan uses. Each is a small protocol, so a test can run a whole
/// scan against a network that only exists in memory.
struct ScanEnvironment: Sendable {
    var interfaces: any InterfaceReading
    var ping: any PingSocketProviding
    var neighbours: any NeighbourTable
    var hostnames: any HostnameResolving
    var netBIOS: any NetBIOSResolving
    var bonjour: any BonjourBrowsing
    var ports: any PortProbing
    var mdns: any MDNSAsking
    var upnp: any UPnPSearching
    var vendors: any VendorLookup

    /// The real network of this Mac.
    static func system(vendors: any VendorLookup) -> ScanEnvironment {
        ScanEnvironment(
            interfaces: SystemInterfaces(),
            ping: SystemPingSockets(),
            neighbours: SystemNeighbours(),
            hostnames: ReverseDNS(),
            netBIOS: NetBIOSNodeStatus(),
            bonjour: SystemBonjour(),
            ports: SocketPortProber(),
            mdns: SocketMDNS(),
            upnp: SystemUPnP(),
            vendors: vendors
        )
    }
}

/// Scans a subnet for devices and tells what it finds while it is still looking.
///
/// All work happens off the main actor. Results arrive as a stream of events; read it from
/// any task, including one on the main actor:
///
///     for await event in scanner.scan(subnet) { ... }
///
/// To stop a scan, cancel the task that reads the stream (or stop reading and drop it). All
/// work then stops, and every socket and Bonjour browser is closed.
///
/// Foundation has a class of the same name. In a file that imports Foundation, write
/// `SeineKit.Scanner`.
public final class Scanner: Sendable {
    private let environment: ScanEnvironment
    private let running = Mutex<Int>(0)

    /// - Parameter vendors: Where manufacturer names come from. Without one, devices have no
    ///   vendor, except that private addresses are still recognised.
    public convenience init(vendors: any VendorLookup = NoVendors()) {
        self.init(environment: .system(vendors: vendors))
    }

    init(environment: ScanEnvironment) {
        self.environment = environment
    }

    /// The number of scans that still have work running. Back to zero shortly after a scan
    /// finished or was cancelled.
    public var activeScanCount: Int {
        running.withLock { $0 }
    }

    /// Starts a scan of `subnet`. The stream ends after `.finished` or `.failed`, or without
    /// either when the scan is cancelled.
    ///
    /// Several scans can run at the same time, each with its own stream.
    public func scan(_ subnet: Subnet, options: ScanOptions = ScanOptions()) -> AsyncStream<ScanEvent> {
        let (stream, events) = AsyncStream.makeStream(of: ScanEvent.self)
        running.withLock { $0 += 1 }
        // The scan outlives this call and is tied to the stream, not to the caller's task: an
        // unstructured task is the only fit. Everything below it is structured, so cancelling
        // this one task cancels all of it.
        let task = Task {
            await ScanRun(subnet: subnet, options: options, environment: self.environment, events: events).run()
            events.finish()
            self.running.withLock { $0 -= 1 }
        }
        events.onTermination = { _ in task.cancel() }
        return stream
    }
}

/// One scan from start to end.
private struct ScanRun: Sendable {
    let subnet: Subnet
    let options: ScanOptions
    let environment: ScanEnvironment
    let events: AsyncStream<ScanEvent>.Continuation

    func run() async {
        let started = ContinuousClock.now
        let hosts: [IPv4Address]
        do {
            hosts = try subnet.hosts(limit: options.maximumHosts)
        } catch {
            switch error {
            case let .tooManyHosts(count, limit): events.yield(.failed(.tooManyHosts(count: count, limit: limit)))
            }
            return
        }

        // A Mac whose interfaces cannot be read can still scan; it just cannot mark itself or
        // the gateway.
        let interfaces = await (try? environment.interfaces.interfaces()) ?? []
        // A method that is switched off is not touched at all: no socket, no read of the table.
        let socket = options.usesPing ? try? environment.ping.open() : nil
        defer { socket?.close() }
        let firstTable = options.usesARP ? try? await environment.neighbours.entries() : nil
        guard !Task.isCancelled else { return }
        // With ping and ARP both switched off, what Bonjour announces is all there is.
        let listensOnly = !options.usesPing && !options.usesARP && options.browsesBonjour
        guard socket != nil || firstTable != nil || listensOnly else {
            events.yield(.failed(.discoveryUnavailable))
            return
        }

        let hostnames = options.resolvesHostnames || options.resolvesNetBIOS ? AsyncStream.makeStream(of: IPv4Address.self) : nil
        let ports = options.ports.isEmpty ? nil : AsyncStream.makeStream(of: IPv4Address.self)
        let identities = options.asksDevices ? AsyncStream.makeStream(of: IPv4Address.self) : nil
        let session = ScanSession(
            ledger: DeviceLedger(context: DeviceLedger.Context(
                vendors: environment.vendors,
                gateways: Set(interfaces.compactMap(\.gateway)),
                updateInterval: options.updateInterval,
                bonjourFindsDevices: listensOnly
            )),
            total: hosts.count,
            events: events,
            hostnameQueue: hostnames?.continuation,
            portQueue: ports?.continuation,
            identityQueue: identities?.continuation
        )

        events.yield(.started(totalHosts: hosts.count))
        let own = interfaces.filter { subnet.hostRange.contains($0.address) }
        for interface in own {
            await session.observe(.thisMac(interface.macAddress), for: interface.address)
        }

        await withTaskGroup(of: Void.self) { background in
            // These two run for as long as the scan does and are stopped when the work is done.
            if options.browsesBonjour {
                background.addTask { await browseBonjour(into: session, ownAddresses: own.map(\.address)) }
            }
            background.addTask { await flushSteadily(session) }

            await withTaskGroup(of: Void.self) { work in
                work.addTask {
                    if listensOnly {
                        // Nothing is sent. The Bonjour browsers run next to this and report
                        // what they hear; this only decides how long that goes on.
                        try? await Task.sleep(for: max(options.bonjourListenTime, .zero))
                        await session.markAllHostsDone()
                    } else {
                        await discover(hosts, socket: socket, firstTable: firstTable, session: session)
                    }
                    await session.discoveryEnded()
                }
                if let queue = hostnames?.stream {
                    work.addTask { await resolveHostnames(of: queue, session: session) }
                }
                if let queue = ports?.stream {
                    work.addTask { await scanPorts(of: queue, session: session) }
                }
                if let queue = identities?.stream {
                    work.addTask { await askDevices(queue, session: session) }
                }
                if options.searchesUPnP {
                    work.addTask { await searchUPnP(from: own.first?.address, session: session) }
                }
            }
            background.cancelAll()
        }

        // A cancelled scan ends without a verdict: it neither finished nor failed.
        guard !Task.isCancelled else { return }
        await session.flush(force: true)
        events.yield(.finished(ScanSummary(
            subnet: subnet,
            hostsScanned: hosts.count,
            devicesFound: await session.deviceCount,
            duration: started.duration(to: .now),
            usedPing: socket != nil,
            usedARP: firstTable != nil
        )))
    }

    /// Finds the devices: pings every host while the ARP table fills, and reads the table a
    /// few times along the way and once at the end.
    private func discover(_ hosts: [IPv4Address], socket: (any PingSocket)?, firstTable: [ARPEntry]?, session: ScanSession) async {
        await withTaskGroup(of: Void.self) { group in
            if let socket {
                group.addTask {
                    let sweep = PingSweep(
                        hosts: hosts,
                        socket: socket,
                        timeout: options.pingTimeout,
                        retries: options.pingRetries,
                        packetsPerSecond: options.pingsPerSecond,
                        concurrentPings: options.concurrentPings
                    )
                    await sweep.run(timeToLive: { await session.observe(.timeToLive($1), for: $0) }) {
                        await session.record($0)
                    }
                }
            }
            guard let firstTable else {
                await group.waitForAll()
                return
            }
            // What the table already knows is shown at once, before anything is sent.
            await session.observe(neighbours: firstTable, in: subnet)
            group.addTask { await environment.neighbours.solicit(hosts) }
            for _ in 0..<max(0, options.arpPolls) {
                do { try await Task.sleep(for: options.arpPollInterval) } catch { return }
                await readNeighbours(into: session)
            }
            await group.waitForAll()
            await readNeighbours(into: session)
        }
        if socket == nil { await session.markAllHostsDone() }
    }

    private func readNeighbours(into session: ScanSession) async {
        guard let entries = try? await environment.neighbours.entries() else { return }
        await session.observe(neighbours: entries, in: subnet)
    }

    /// Looks up the name of every device that is found: in reverse DNS first, and when the
    /// device is still without a name after that, over NetBIOS. Each lookup is its own task
    /// with its own timeout, so a slow one holds up nothing but itself.
    private func resolveHostnames(of devices: AsyncStream<IPv4Address>, session: ScanSession) async {
        await forEachConcurrently(devices, limit: options.concurrentHostnameLookups) { address in
            if options.resolvesHostnames, let name = await environment.hostnames.hostname(of: address, timeout: options.hostnameTimeout) {
                await session.observe(.hostname(name), for: address)
                return
            }
            // Bonjour may have named the device in the meantime; then it is left alone.
            guard options.resolvesNetBIOS, !Task.isCancelled, await !session.hasHostname(address),
                  let name = await environment.netBIOS.name(of: address, timeout: options.netBIOSTimeout)
            else { return }
            await session.observe(.netBIOSName(name), for: address)
        }
    }

    /// Asks every device that is found for its name and its services.
    private func askDevices(_ devices: AsyncStream<IPv4Address>, session: ScanSession) async {
        await forEachConcurrently(devices, limit: options.concurrentDeviceQuestions) { address in
            guard let identity = await environment.mdns.identity(of: address, timeout: options.deviceAnswerTimeout) else { return }
            if let name = identity.hostname { await session.observe(.announcedName(name), for: address) }
            if !identity.serviceTypes.isEmpty { await session.observe(.serviceTypes(identity.serviceTypes), for: address) }
        }
    }

    /// Attaches what devices say over UPnP to the devices of this subnet.
    private func searchUPnP(from local: IPv4Address?, session: ScanSession) async {
        for await sighting in environment.upnp.devices(from: local, listenTime: options.upnpListenTime)
            where subnet.hostRange.contains(sighting.address) {
            await session.observe(.upnp(sighting.description), for: sighting.address)
        }
    }

    /// Scans the ports of every device that is found: a few devices at a time, and on each
    /// device a few ports at a time.
    private func scanPorts(of devices: AsyncStream<IPv4Address>, session: ScanSession) async {
        await forEachConcurrently(devices, limit: options.concurrentPortScans) { address in
            await forEachConcurrently(options.ports, limit: options.concurrentPortsPerDevice) { service in
                guard await environment.ports.isOpen(address, port: service.port, timeout: options.portTimeout) else { return }
                await session.observe(.openPort(service), for: address)
            }
        }
    }

    /// Attaches what Bonjour announces to the devices of this subnet, for as long as the scan
    /// runs. Ending the loop (by cancellation) closes the browsers.
    ///
    /// This Mac's own services resolve to the loopback address, since that is the shortest way
    /// to itself. They belong to this Mac's addresses on the scanned network.
    private func browseBonjour(into session: ScanSession, ownAddresses: [IPv4Address]) async {
        let loopback = IPv4Address(127, 0, 0, 0)...IPv4Address(127, 255, 255, 255)
        for await sighting in environment.bonjour.sightings() {
            let addresses = loopback.contains(sighting.address) ? ownAddresses : [sighting.address]
            for address in addresses where subnet.hostRange.contains(address) {
                await session.observe(.bonjour(sighting.service, hostname: sighting.hostname), for: address)
            }
        }
    }

    /// Reports progress and device updates at a steady beat until cancelled.
    private func flushSteadily(_ session: ScanSession) async {
        let beat = min(options.updateInterval, .milliseconds(100))
        while true {
            do { try await Task.sleep(for: max(beat, .milliseconds(10))) } catch { return }
            await session.flush()
        }
    }
}
