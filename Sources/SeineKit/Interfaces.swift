import Darwin

/// One network interface of this Mac that is up and has an IPv4 address.
public struct NetworkInterface: Identifiable, Hashable, Sendable {
    /// The system name, such as `en0`.
    public var name: String
    /// This Mac's own address on the interface.
    public var address: IPv4Address
    public var netmask: IPv4Address
    /// The network the interface is on. `subnet.range` is every address of it.
    public var subnet: Subnet
    /// Nil for an interface without a hardware address.
    public var macAddress: MACAddress?
    /// The router that traffic to the rest of the world goes through, when the interface has one.
    public var gateway: IPv4Address?

    /// An interface can carry several addresses, so the name alone does not identify a row.
    public var id: String { "\(name)/\(address)" }

    public init(name: String, address: IPv4Address, netmask: IPv4Address, subnet: Subnet, macAddress: MACAddress?, gateway: IPv4Address?) {
        self.name = name
        self.address = address
        self.netmask = netmask
        self.subnet = subnet
        self.macAddress = macAddress
        self.gateway = gateway
    }
}

/// The networks this Mac is connected to.
public enum LocalNetwork {
    /// The active IPv4 interfaces, sorted by name. Loopback and point-to-point interfaces (VPN
    /// tunnels) are left out: there is no local network behind them to scan. The read happens
    /// off the caller's thread.
    public static func interfaces() async throws -> [NetworkInterface] {
        try await SystemInterfaces().interfaces()
    }
}

/// Where the scanner learns which addresses are this Mac's own and which is the gateway.
/// A protocol so tests can describe a Mac that does not exist.
protocol InterfaceReading: Sendable {
    func interfaces() async throws -> [NetworkInterface]
}

/// Reads the interfaces from the system: addresses with `getifaddrs`, gateways from the
/// routing table.
struct SystemInterfaces: InterfaceReading {
    func interfaces() async throws -> [NetworkInterface] {
        let read = await runBlocking(on: BlockingWork.queue) { Self.read() }
        guard let read else { throw CancellationError() }
        return try read.get()
    }

    /// The four address bytes of a netmask. The kernel cuts trailing zero bytes off a mask and
    /// shortens its stated length to match, so a /24 can arrive as seven bytes; what is missing
    /// is zero.
    static func maskBytes(_ socketAddress: [UInt8]) -> [UInt8] {
        let present = Array(socketAddress.dropFirst(4).prefix(4))
        return present + [UInt8](repeating: 0, count: 4 - present.count)
    }

    /// The hardware address in a link-level socket address, or nil when the system withholds
    /// it. A program that may not see hardware addresses gets `02:00:00:00:00:00` for every
    /// interface instead of an error; passing that on as this Mac's address would be a lie.
    static func hardwareAddress(_ socketAddress: [UInt8]) -> MACAddress? {
        guard let address = RouteTables.linkAddress(socketAddress), address.rawValue != 0x0200_0000_0000 else { return nil }
        return address
    }

    /// The blocking read. Runs on the queue for blocking work.
    static func read() -> Result<[NetworkInterface], SystemReadError> {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return .failure(.failed(code: errno)) }
        defer { freeifaddrs(list) }

        // A route dump that fails only costs the gateways, not the interfaces.
        let gateways = (try? RouteSysctl.dump(flags: RTF_GATEWAY).get()).map(RouteTables.defaultGateways) ?? [:]

        var hardware: [String: MACAddress] = [:]
        var found: [NetworkInterface] = []
        var cursor = list
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            guard let address = entry.pointee.ifa_addr else { continue }
            let name = String(cString: entry.pointee.ifa_name)
            switch Int32(address.pointee.sa_family) {
            case AF_LINK:
                hardware[name] = hardwareAddress(Sockets.bytes(of: address))
            case AF_INET:
                let flags = Int32(bitPattern: entry.pointee.ifa_flags)
                guard flags & IFF_UP != 0, flags & IFF_RUNNING != 0,
                      flags & IFF_LOOPBACK == 0, flags & IFF_POINTOPOINT == 0,
                      let mask = entry.pointee.ifa_netmask,
                      let own = IPv4Address(networkBytes: Sockets.bytes(of: address).dropFirst(4)),
                      let netmask = IPv4Address(networkBytes: Self.maskBytes(Sockets.bytes(of: mask))),
                      let subnet = Subnet(address: own, netmask: netmask)
                else { continue }
                found.append(NetworkInterface(
                    name: name,
                    address: own,
                    netmask: netmask,
                    subnet: subnet,
                    macAddress: nil,
                    gateway: gateways[Int(if_nametoindex(name))]
                ))
            default:
                continue
            }
        }
        // The hardware address of an interface is a separate entry in the list, which can come
        // before or after its IPv4 address. So it is filled in at the end.
        return .success(found.map { interface in
            var interface = interface
            interface.macAddress = hardware[interface.name]
            return interface
        }.sorted { ($0.name, $0.address) < ($1.name, $1.address) })
    }
}
