import Foundation

/// One thing a scan learned about an address.
enum Observation: Equatable, Sendable {
    case pingReply(roundTrip: Duration)
    /// The ARP table has a complete entry for the address.
    case neighbour(MACAddress)
    /// The address is this Mac's own, on an interface with this hardware address.
    case thisMac(MACAddress?)
    /// The name from reverse DNS.
    case hostname(String)
    /// The name the device gives when asked over NetBIOS. Only fills an empty place: every
    /// other source of a name is trusted more.
    case netBIOSName(String)
    case bonjour(BonjourService, hostname: String?)
    case openPort(PortService)
    /// The name the device gave when it was asked over multicast DNS. Fills an empty place.
    case announcedName(String)
    /// The service types the device listed when it was asked.
    case serviceTypes([String])
    case upnp(UPnPDescription)
    /// The time to live of its echo reply.
    case timeToLive(Int)

    /// Whether this is kept for an address that is not found yet. Bonjour and UPnP often speak
    /// before the ping is answered.
    var waitsForDevice: Bool {
        switch self {
        case .bonjour, .upnp: true
        default: false
        }
    }

    var isBonjour: Bool {
        if case .bonjour = self { true } else { false }
    }

    /// Whether this alone proves a device is there. A device counts as found when it answered
    /// ping or has a complete ARP entry; this Mac is there by definition. The rest only adds to
    /// a device that was found.
    var provesPresence: Bool {
        switch self {
        case .pingReply, .neighbour, .thisMac: true
        case .hostname, .netBIOSName, .bonjour, .openPort, .announcedName, .serviceTypes, .upnp, .timeToLive: false
        }
    }
}

/// The devices of one scan and what still has to be told about them.
///
/// A pure value: it merges observations into devices and decides when an update of a device
/// is due, but never emits anything and never reads a clock. The caller passes the time in.
struct DeviceLedger: Sendable {
    typealias Instant = ContinuousClock.Instant

    /// What the ledger has to know about the network to fill in a device.
    struct Context: Sendable {
        var vendors: any VendorLookup
        var gateways: Set<IPv4Address>
        /// The least time between two reports of the same device. Enrichment results trickle
        /// in one by one; this folds them into a few updates per second, so a list on screen
        /// does not redraw for every single port.
        var updateInterval: Duration
        /// Whether a Bonjour announcement alone counts as a device being there. Only so in a
        /// scan that has nothing else to find devices with.
        var bonjourFindsDevices = false
    }

    private let context: Context
    private(set) var devices: [IPv4Address: Device] = [:]
    /// The devices that changed since they were last reported.
    private var changed: Set<IPv4Address> = []
    private var lastReported: [IPv4Address: Instant] = [:]
    /// Where the host name came from reverse DNS, which a Bonjour name does not replace.
    private var namedByDNS: Set<IPv4Address> = []
    /// Bonjour and UPnP sightings of addresses that are not found yet.
    private var waiting: [IPv4Address: [Observation]] = [:]

    init(context: Context) {
        self.context = context
    }

    /// Merges one observation. Returns the device when this is the first time it is seen, to
    /// be reported as found at once. Anything later is collected for `dueUpdates`.
    mutating func record(_ observation: Observation, for address: IPv4Address, at now: Instant, date: Date) -> Device? {
        if var device = devices[address] {
            let before = device
            merge(observation, into: &device, date: date)
            devices[address] = device
            // A device that was merely seen again has nothing new to show.
            device.lastSeen = before.lastSeen
            if device != before { changed.insert(address) }
            return nil
        }
        guard observation.provesPresence || (context.bonjourFindsDevices && observation.isBonjour) else {
            if observation.waitsForDevice { waiting[address, default: []].append(observation) }
            return nil
        }
        var device = Device(
            address: address,
            isGateway: context.gateways.contains(address),
            firstSeen: date,
            lastSeen: date
        )
        merge(observation, into: &device, date: date)
        for earlier in waiting.removeValue(forKey: address) ?? [] {
            merge(earlier, into: &device, date: date)
        }
        devices[address] = device
        lastReported[address] = now
        return device
    }

    /// The changed devices whose last report is at least the update interval ago, in address
    /// order. They count as reported from `now`. With `force` every changed device is returned,
    /// which is how a scan ends: nothing may be left untold.
    mutating func dueUpdates(at now: Instant, force: Bool = false) -> [Device] {
        let due = changed.filter { address in
            guard !force, let last = lastReported[address] else { return true }
            return last.duration(to: now) >= context.updateInterval
        }
        changed.subtract(due)
        for address in due { lastReported[address] = now }
        return due.sorted().compactMap { devices[$0] }
    }

    private mutating func merge(_ observation: Observation, into device: inout Device, date: Date) {
        switch observation {
        case let .pingReply(roundTrip):
            device.roundTripTime = roundTrip
            device.lastSeen = date
        case let .neighbour(mac):
            setMAC(mac, of: &device)
            device.lastSeen = date
        case let .thisMac(mac):
            device.isThisMac = true
            if let mac { setMAC(mac, of: &device) }
            device.lastSeen = date
        case let .hostname(name):
            device.hostname = name
            namedByDNS.insert(device.address)
        case let .netBIOSName(name):
            if device.hostname == nil { device.hostname = name }
        case let .bonjour(service, hostname):
            if !device.services.contains(service) {
                // The type was known without an instance; now it has one.
                device.services.removeAll { $0.type == service.type && $0.name.isEmpty }
                device.services.append(service)
                device.services.sort()
            }
            if let hostname, !namedByDNS.contains(device.address) { device.hostname = hostname }
            device.lastSeen = date
        case let .announcedName(name):
            if device.hostname == nil { device.hostname = name }
        case let .serviceTypes(types):
            let known = Set(device.services.map { $0.type.lowercased() })
            for type in types where !known.contains(type.lowercased()) {
                device.services.append(BonjourService(type: type, name: ""))
            }
            device.services.sort()
        case let .upnp(description):
            device.description = description
        case let .timeToLive(hops):
            device.timeToLive = hops
        case let .openPort(port):
            if !device.openPorts.contains(port) {
                device.openPorts.append(port)
                device.openPorts.sort { $0.port < $1.port }
            }
        }
    }

    private func setMAC(_ mac: MACAddress, of device: inout Device) {
        guard device.mac != mac else { return }
        device.mac = mac
        device.vendor = context.vendors.vendor(of: mac)
    }
}
