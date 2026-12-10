import Foundation

/// A service a device announces over Bonjour.
public struct BonjourService: Hashable, Comparable, Sendable {
    /// The service type with its protocol, such as `_airplay._tcp`.
    public let type: String
    /// The name of this instance, such as `Living Room`. Empty for a type the device listed
    /// when it was asked, without an instance having been heard.
    public let name: String

    public init(type: String, name: String) {
        self.type = type
        self.name = name
    }

    public static func < (left: BonjourService, right: BonjourService) -> Bool {
        (left.type, left.name) < (right.type, right.name)
    }
}

/// One device found on the network, with everything learned about it so far. A scan reports
/// a device as soon as it is found and again each time more becomes known.
public struct Device: Identifiable, Hashable, Sendable {
    public var address: IPv4Address
    /// Nil until the ARP table shows it. Stays nil for a device behind a router.
    public var mac: MACAddress?
    public var vendor: Vendor?
    /// The name from reverse DNS, or else the host name the device announces over Bonjour.
    public var hostname: String?
    /// Sorted by type, then name.
    public var services: [BonjourService]
    /// Sorted by port number.
    public var openPorts: [PortService]
    /// How long the echo reply took. Nil when the device did not answer ping.
    public var roundTripTime: Duration?
    /// The time to live its echo reply arrived with. Systems start from different values, so
    /// this hints at what runs on the device. Nil when it did not answer ping.
    public var timeToLive: Int?
    /// What the device says about itself over UPnP. Nil when it does not speak it.
    public var description: UPnPDescription?
    public var isGateway: Bool
    public var isThisMac: Bool
    public var firstSeen: Date
    /// The last moment the device gave a sign of life. A change of this date alone is not
    /// reported as an update.
    public var lastSeen: Date

    public var id: IPv4Address { address }

    public init(
        address: IPv4Address,
        mac: MACAddress? = nil,
        vendor: Vendor? = nil,
        hostname: String? = nil,
        services: [BonjourService] = [],
        openPorts: [PortService] = [],
        roundTripTime: Duration? = nil,
        timeToLive: Int? = nil,
        description: UPnPDescription? = nil,
        isGateway: Bool = false,
        isThisMac: Bool = false,
        firstSeen: Date,
        lastSeen: Date
    ) {
        self.address = address
        self.mac = mac
        self.vendor = vendor
        self.hostname = hostname
        self.services = services
        self.openPorts = openPorts
        self.roundTripTime = roundTripTime
        self.timeToLive = timeToLive
        self.description = description
        self.isGateway = isGateway
        self.isThisMac = isThisMac
        self.firstSeen = firstSeen
        self.lastSeen = lastSeen
    }

    /// What to call the device: its host name, or else the name of a service it announces,
    /// or else the name it gives over UPnP. Nil when it has none of these.
    public var name: String? {
        hostname ?? services.first { !$0.name.isEmpty }?.name ?? description?.friendlyName
    }
}
