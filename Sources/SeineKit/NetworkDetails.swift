import CoreWLAN
import Darwin
import Foundation
import SystemConfiguration

/// What kind of connection an interface is.
public enum InterfaceKind: Hashable, Sendable {
    case wifi
    /// A wired port, built in or in an adapter or dock.
    case ethernet
    /// Anything else the system knows: a bridge, a tethered phone, a virtual interface.
    case other
}

/// The part of the radio spectrum a Wi-Fi network uses.
public enum WiFiBand: Hashable, Sendable {
    case ghz2
    case ghz5
    case ghz6
}

/// How a Wi-Fi network is protected.
public enum WiFiSecurity: Hashable, Sendable {
    /// No password and no encryption.
    case open
    case wep
    case wpaPersonal
    case wpa2Personal
    case wpa3Personal
    case wpaEnterprise
    case wpa2Enterprise
    case wpa3Enterprise
    /// No password, but encrypted all the same ("Enhanced Open").
    case owe
    /// Protected in a way the system does not name.
    case unknown
}

/// Everything worth showing about one network connection of this Mac. All of it is read from
/// the Mac itself; nothing here asks an outside server. What cannot be found out is nil, or
/// empty for a list.
public struct NetworkDetails: Hashable, Sendable {
    /// The system name, such as `en0`.
    public var interfaceName: String
    /// Nil for an interface the system configuration does not list.
    public var kind: InterfaceKind?
    /// The name System Settings shows for the port, such as `Wi-Fi` or `USB 10/100/1000 LAN`.
    public var hardwarePortName: String?
    /// This Mac's own IPv4 address on the interface.
    public var address: IPv4Address?
    public var netmask: IPv4Address?
    public var subnet: Subnet?
    /// The address that reaches every device of the subnet. Nil for a subnet too small to
    /// have one (a /31 or /32).
    public var broadcast: IPv4Address?
    public var gateway: IPv4Address?
    public var macAddress: MACAddress?
    /// The DNS servers this Mac uses, in the order it tries them.
    public var dnsServers: [String]
    /// The domains tried behind a name without dots.
    public var searchDomains: [String]
    /// The IPv6 addresses of the interface. A link-local one ends in `%` and the interface
    /// name, as the system writes it.
    public var ipv6Addresses: [String]
    /// The largest packet the interface sends in one piece, in bytes.
    public var mtu: Int?
    /// The speed of the link in bits per second. For Wi-Fi the rate it sends at right now,
    /// which moves with the signal.
    public var linkSpeed: Int?
    /// The name of the Wi-Fi network. The system only tells it to an app that may use
    /// Location Services; without that permission it is nil. It is never asked for here.
    public var wifiSSID: String?
    /// The channel the Wi-Fi network is on. Like everything below about Wi-Fi it is nil for
    /// another kind of interface and while the Mac is not on a Wi-Fi network.
    public var wifiChannel: Int?
    public var wifiBand: WiFiBand?
    /// The width of the channel in MHz: 20, 40, 80 or 160.
    public var wifiChannelWidth: Int?
    /// The strength of the signal in dBm. Closer to zero is stronger: -50 is good, -80 weak.
    public var wifiRSSI: Int?
    /// The noise on the channel in dBm. Further from zero is quieter.
    public var wifiNoise: Int?
    /// The rate the Mac sends at right now, in Mbit/s.
    public var wifiTransmitRate: Double?
    public var wifiSecurity: WiFiSecurity?
    /// The DHCP server that handed out this Mac's address. Nil for an address that was set
    /// by hand, as are the two below.
    public var dhcpServer: IPv4Address?
    /// When the address was handed out or last renewed.
    public var dhcpLeaseStart: Date?
    /// How long the address may be kept, counted from `dhcpLeaseStart`.
    public var dhcpLeaseDuration: Duration?

    public init(
        interfaceName: String,
        kind: InterfaceKind? = nil,
        hardwarePortName: String? = nil,
        address: IPv4Address? = nil,
        netmask: IPv4Address? = nil,
        subnet: Subnet? = nil,
        broadcast: IPv4Address? = nil,
        gateway: IPv4Address? = nil,
        macAddress: MACAddress? = nil,
        dnsServers: [String] = [],
        searchDomains: [String] = [],
        ipv6Addresses: [String] = [],
        mtu: Int? = nil,
        linkSpeed: Int? = nil,
        wifiSSID: String? = nil,
        wifiChannel: Int? = nil,
        wifiBand: WiFiBand? = nil,
        wifiChannelWidth: Int? = nil,
        wifiRSSI: Int? = nil,
        wifiNoise: Int? = nil,
        wifiTransmitRate: Double? = nil,
        wifiSecurity: WiFiSecurity? = nil,
        dhcpServer: IPv4Address? = nil,
        dhcpLeaseStart: Date? = nil,
        dhcpLeaseDuration: Duration? = nil
    ) {
        self.interfaceName = interfaceName
        self.kind = kind
        self.hardwarePortName = hardwarePortName
        self.address = address
        self.netmask = netmask
        self.subnet = subnet
        self.broadcast = broadcast
        self.gateway = gateway
        self.macAddress = macAddress
        self.dnsServers = dnsServers
        self.searchDomains = searchDomains
        self.ipv6Addresses = ipv6Addresses
        self.mtu = mtu
        self.linkSpeed = linkSpeed
        self.wifiSSID = wifiSSID
        self.wifiChannel = wifiChannel
        self.wifiBand = wifiBand
        self.wifiChannelWidth = wifiChannelWidth
        self.wifiRSSI = wifiRSSI
        self.wifiNoise = wifiNoise
        self.wifiTransmitRate = wifiTransmitRate
        self.wifiSecurity = wifiSecurity
        self.dhcpServer = dhcpServer
        self.dhcpLeaseStart = dhcpLeaseStart
        self.dhcpLeaseDuration = dhcpLeaseDuration
    }

    /// Puts the three sources together: the interface as the scanner knows it, what the
    /// system tells about its hardware, and the DNS settings.
    init(interface: NetworkInterface, facts: InterfaceFacts, dns: DNSConfiguration) {
        self.init(
            interfaceName: interface.name,
            kind: facts.kind,
            hardwarePortName: facts.hardwarePortName,
            address: interface.address,
            netmask: interface.netmask,
            subnet: interface.subnet,
            broadcast: interface.subnet.prefixLength < 31 ? interface.subnet.broadcast : nil,
            gateway: interface.gateway,
            macAddress: interface.macAddress,
            dnsServers: dns.servers,
            searchDomains: dns.searchDomains,
            ipv6Addresses: facts.ipv6Addresses,
            mtu: facts.mtu,
            linkSpeed: facts.linkSpeed,
            wifiSSID: facts.wifi?.ssid,
            wifiChannel: facts.wifi?.channel,
            wifiBand: facts.wifi?.band,
            wifiChannelWidth: facts.wifi?.channelWidth,
            wifiRSSI: facts.wifi?.rssi,
            wifiNoise: facts.wifi?.noise,
            wifiTransmitRate: facts.wifi?.transmitRate,
            wifiSecurity: facts.wifi?.security,
            dhcpServer: facts.dhcp?.server,
            dhcpLeaseStart: facts.dhcp?.leaseStart,
            dhcpLeaseDuration: facts.dhcp?.leaseDuration
        )
    }
}

extension LocalNetwork {
    /// Everything known about one interface, for an information screen. The reads happen off
    /// the caller's thread and nothing leaves this Mac. A part that cannot be read is left
    /// empty; the rest is still given.
    public static func details(for interface: NetworkInterface) async -> NetworkDetails {
        await details(for: interface, facts: SystemInterfaceFacts(), dns: SystemDNSConfiguration())
    }

    static func details(for interface: NetworkInterface, facts: any InterfaceFactsReading, dns: any DNSConfigurationReading) async -> NetworkDetails {
        async let hardware = facts.facts(forInterface: interface.name)
        async let settings = dns.dnsConfiguration()
        return await NetworkDetails(interface: interface, facts: hardware, dns: settings)
    }
}

/// What the system tells about one interface beyond its IPv4 address.
struct InterfaceFacts: Equatable, Sendable {
    var kind: InterfaceKind?
    var hardwarePortName: String?
    var ipv6Addresses: [String] = []
    var mtu: Int?
    /// Bits per second.
    var linkSpeed: Int?
    /// What only a Wi-Fi interface has. Nil for every other kind.
    var wifi: WiFiFacts?
    /// Nil for an interface whose address did not come from a DHCP server.
    var dhcp: DHCPLease?
}

/// What the Wi-Fi radio tells about the network it is on. A value the radio reports as zero
/// means "not on a network" and is kept as nil.
struct WiFiFacts: Equatable, Sendable {
    var ssid: String?
    var channel: Int?
    var band: WiFiBand?
    /// MHz.
    var channelWidth: Int?
    /// dBm.
    var rssi: Int?
    /// dBm.
    var noise: Int?
    /// Mbit/s.
    var transmitRate: Double?
    var security: WiFiSecurity?

    init(
        ssid: String? = nil,
        channel: Int? = nil,
        band: WiFiBand? = nil,
        channelWidth: Int? = nil,
        rssi: Int? = nil,
        noise: Int? = nil,
        transmitRate: Double? = nil,
        security: WiFiSecurity? = nil
    ) {
        self.ssid = ssid
        self.channel = channel
        self.band = band
        self.channelWidth = channelWidth
        self.rssi = rssi
        self.noise = noise
        self.transmitRate = transmitRate
        self.security = security
    }

    /// Reads the radio. Runs on the queue for blocking work: CoreWLAN asks another process.
    init(_ interface: CWInterface) {
        ssid = interface.ssid()
        // Without a channel the Mac is on no network, and the rest would be leftovers.
        guard let radio = interface.wlanChannel() else { return }
        channel = radio.channelNumber > 0 ? radio.channelNumber : nil
        band = WiFiBand(radio.channelBand)
        channelWidth = WiFiFacts.megahertz(radio.channelWidth)
        rssi = interface.rssiValue() != 0 ? interface.rssiValue() : nil
        noise = interface.noiseMeasurement() != 0 ? interface.noiseMeasurement() : nil
        transmitRate = interface.transmitRate() > 0 ? interface.transmitRate() : nil
        security = WiFiSecurity(interface.security())
    }

    static func megahertz(_ width: CWChannelWidth) -> Int? {
        switch width {
        case .width20MHz: 20
        case .width40MHz: 40
        case .width80MHz: 80
        case .width160MHz: 160
        case .widthUnknown: nil
        @unknown default: nil
        }
    }
}

extension WiFiBand {
    init?(_ band: CWChannelBand) {
        switch band {
        case .band2GHz: self = .ghz2
        case .band5GHz: self = .ghz5
        case .band6GHz: self = .ghz6
        case .bandUnknown: return nil
        @unknown default: return nil
        }
    }
}

extension WiFiSecurity {
    /// The system knows more kinds than are worth telling apart. A network that accepts two
    /// generations at once ("mixed" or "transition") is named after the older one: that is
    /// the protection a device on it may be getting.
    init(_ security: CWSecurity) {
        switch security {
        case .none: self = .open
        case .WEP, .dynamicWEP: self = .wep
        case .wpaPersonal, .wpaPersonalMixed: self = .wpaPersonal
        case .wpa2Personal, .wpa3Transition: self = .wpa2Personal
        case .wpa3Personal: self = .wpa3Personal
        case .wpaEnterprise, .wpaEnterpriseMixed: self = .wpaEnterprise
        case .wpa2Enterprise: self = .wpa2Enterprise
        case .wpa3Enterprise: self = .wpa3Enterprise
        case .OWE, .oweTransition: self = .owe
        // "Personal" and "enterprise" without a generation, and whatever comes later.
        case .personal, .enterprise, .unknown: self = .unknown
        @unknown default: self = .unknown
        }
    }
}

/// What a DHCP server granted this Mac.
struct DHCPLease: Equatable, Sendable {
    var server: IPv4Address?
    var leaseStart: Date?
    var leaseDuration: Duration?

    /// Reads the lease from the raw DHCP options as the system keeps them. Pure.
    ///
    /// - Parameters:
    ///   - serverIdentifier: Option 54: the four bytes of the server's address.
    ///   - leaseTime: Option 51: the length of the lease in seconds, four bytes, most
    ///     significant first.
    ///
    /// An option of another length is damaged and gives nil for its field. Nil as a whole when
    /// nothing at all is known.
    init?(serverIdentifier: [UInt8]?, leaseTime: [UInt8]?, leaseStart: Date?) {
        server = serverIdentifier.flatMap { $0.count == 4 ? IPv4Address(networkBytes: $0) : nil }
        leaseDuration = leaseTime.flatMap { bytes in
            bytes.count == 4 ? .seconds(Int64(bytes.reduce(UInt32(0)) { $0 << 8 | UInt32($1) })) : nil
        }
        self.leaseStart = leaseStart
        guard server != nil || leaseDuration != nil || leaseStart != nil else { return nil }
    }
}

/// The DNS settings of this Mac.
struct DNSConfiguration: Equatable, Sendable {
    var servers: [String] = []
    var searchDomains: [String] = []
}

/// Reads the facts of an interface. A protocol so tests can describe a Mac that does not exist.
protocol InterfaceFactsReading: Sendable {
    func facts(forInterface name: String) async -> InterfaceFacts
}

/// Reads the DNS settings. A protocol so tests need no system configuration.
protocol DNSConfigurationReading: Sendable {
    func dnsConfiguration() async -> DNSConfiguration
}

/// The DNS settings as the system configuration keeps them: the servers and search domains
/// of the primary network service.
struct SystemDNSConfiguration: DNSConfigurationReading {
    func dnsConfiguration() async -> DNSConfiguration {
        await runBlocking(on: BlockingWork.queue, timeout: .seconds(2)) { Self.read() } ?? DNSConfiguration()
    }

    /// The blocking read. Runs on the queue for blocking work.
    static func read() -> DNSConfiguration {
        guard let store = SCDynamicStoreCreate(nil, "SeineKit" as CFString, nil, nil),
              let settings = SCDynamicStoreCopyValue(store, "State:/Network/Global/DNS" as CFString) as? [String: Any]
        else { return DNSConfiguration() }
        return DNSConfiguration(
            servers: settings["ServerAddresses"] as? [String] ?? [],
            searchDomains: settings["SearchDomains"] as? [String] ?? []
        )
    }
}

/// Reads the facts from the system: IPv6 addresses with `getifaddrs`, MTU and speed from the
/// kernel's interface table, kind and port name from the system configuration, and what only
/// Wi-Fi has from CoreWLAN.
struct SystemInterfaceFacts: InterfaceFactsReading {
    func facts(forInterface name: String) async -> InterfaceFacts {
        await runBlocking(on: BlockingWork.queue, timeout: .seconds(3)) { Self.read(name) } ?? InterfaceFacts()
    }

    /// The blocking read. Runs on the queue for blocking work.
    static func read(_ name: String) -> InterfaceFacts {
        var facts = InterfaceFacts()
        facts.ipv6Addresses = ipv6Addresses(of: name)
        if case let .success(table) = InterfaceTable.dump(index: Int32(if_nametoindex(name))), let link = InterfaceTable.link(in: table) {
            facts.mtu = link.mtu
            facts.linkSpeed = link.bitsPerSecond
        }
        if let port = hardwarePort(of: name) {
            facts.kind = port.kind
            facts.hardwarePortName = port.name
        }
        if facts.kind == .wifi, let radio = CWWiFiClient.shared().interface(withName: name) {
            let wifi = WiFiFacts(radio)
            facts.wifi = wifi
            // The rate the radio sends at is the speed of this link.
            if let rate = wifi.transmitRate { facts.linkSpeed = Int(rate * 1_000_000) }
        }
        facts.dhcp = dhcpLease(of: name)
        return facts
    }

    /// The DHCP lease of the network service that runs on an interface, from the system
    /// configuration. Nil when the interface has no service or its address is not from DHCP.
    static func dhcpLease(of name: String) -> DHCPLease? {
        guard let store = SCDynamicStoreCreate(nil, "SeineKit" as CFString, nil, nil),
              let keys = SCDynamicStoreCopyKeyList(store, "State:/Network/Service/[^/]+/IPv4" as CFString) as? [String]
        else { return nil }
        for key in keys {
            guard let address = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any],
                  address["InterfaceName"] as? String == name
            else { continue }
            // The DHCP answer of a service is kept next to its IPv4 settings.
            let lease = String(key.dropLast("IPv4".count)) + "DHCP"
            guard let answer = SCDynamicStoreCopyValue(store, lease as CFString) as? [String: Any] else { continue }
            return DHCPLease(
                serverIdentifier: (answer["Option_54"] as? Data).map { Array($0) },
                leaseTime: (answer["Option_51"] as? Data).map { Array($0) },
                leaseStart: answer["LeaseStartTime"] as? Date
            )
        }
        return nil
    }

    /// The IPv6 addresses of the interface as text, in the order the system lists them.
    static func ipv6Addresses(of name: String) -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var found: [String] = []
        var cursor = list
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            guard let address = entry.pointee.ifa_addr, Int32(address.pointee.sa_family) == AF_INET6,
                  String(cString: entry.pointee.ifa_name) == name
            else { continue }
            // Numeric only: this formats the address and asks nobody for a name.
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            found.append(String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
        }
        return found
    }

    /// What the system configuration knows about the port behind an interface name.
    static func hardwarePort(of name: String) -> (kind: InterfaceKind, name: String?)? {
        guard let ports = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface],
              let port = ports.first(where: { SCNetworkInterfaceGetBSDName($0) as String? == name })
        else { return nil }
        let kind: InterfaceKind = switch SCNetworkInterfaceGetInterfaceType(port) {
        case kSCNetworkInterfaceTypeIEEE80211?: .wifi
        case kSCNetworkInterfaceTypeEthernet?: .ethernet
        default: .other
        }
        return (kind, SCNetworkInterfaceGetLocalizedDisplayName(port) as String?)
    }
}

/// The kernel's table of interfaces, in the form that carries 64-bit counters and speeds.
enum InterfaceTable {
    /// The link properties of an interface.
    struct Link: Equatable, Sendable {
        var mtu: Int?
        var bitsPerSecond: Int?
    }

    /// The records of one interface, in routing socket format. Needs no special rights.
    static func dump(index: Int32) -> Result<[UInt8], SystemReadError> {
        guard index > 0 else { return .failure(.failed(code: ENXIO)) }
        var name: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, index]
        var needed = 0
        guard sysctl(&name, UInt32(name.count), nil, &needed, nil, 0) == 0 else { return .failure(.failed(code: errno)) }
        guard needed > 0 else { return .success([]) }
        // Room to spare, in case an address is added between the two calls.
        var buffer = [UInt8](repeating: 0, count: needed + needed / 4 + 512)
        var size = buffer.count
        let status = buffer.withUnsafeMutableBytes { sysctl(&name, UInt32(name.count), $0.baseAddress, &size, nil, 0) }
        guard status == 0 else { return .failure(.failed(code: errno)) }
        return .success(Array(buffer.prefix(size)))
    }

    /// The link properties in a dump: those of the first interface record in it. Pure: it
    /// never reads past the bytes it is given, whatever lengths the records claim. A value of
    /// zero means the kernel does not know, and is given as nil.
    static func link(in buffer: [UInt8]) -> Link? {
        // Every record starts with its length (two bytes), a version and a type.
        var offset = 0
        while offset + 4 <= buffer.count {
            let length = Int(buffer[offset]) | Int(buffer[offset + 1]) << 8
            guard length >= 4, offset + length <= buffer.count else { return nil }
            if Int32(buffer[offset + 3]) == RTM_IFINFO2 {
                guard length >= MemoryLayout<if_msghdr2>.size else { return nil }
                let header = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self) }
                let mtu = Int(header.ifm_data.ifi_mtu)
                let speed = Int(exactly: header.ifm_data.ifi_baudrate) ?? 0
                return Link(mtu: mtu > 0 ? mtu : nil, bitsPerSecond: speed > 0 ? speed : nil)
            }
            offset += length
        }
        return nil
    }
}
