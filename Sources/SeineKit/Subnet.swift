/// Why a subnet cannot be scanned.
public enum SubnetError: Error, Equatable, Sendable {
    /// The subnet holds more hosts than one scan may cover.
    case tooManyHosts(count: Int, limit: Int)
}

/// A block of IPv4 addresses: a network address and how many leading bits are fixed.
public struct Subnet: Hashable, Sendable, CustomStringConvertible {
    /// The most hosts one scan covers unless the caller asks otherwise: a full /16. Anything
    /// larger is almost always a mistyped prefix, and would take minutes and flood the network.
    public static let defaultHostLimit = 65_534

    /// The first address of the block, with all host bits zero.
    public let network: IPv4Address
    /// The number of fixed leading bits, 0 to 32.
    public let prefixLength: Int

    /// The subnet that `address` lies in. Host bits of the address are dropped, so
    /// `192.168.1.17` with prefix 24 gives `192.168.1.0/24`. Nil for a prefix outside 0 to 32.
    public init?(address: IPv4Address, prefixLength: Int) {
        guard (0...32).contains(prefixLength) else { return nil }
        self.prefixLength = prefixLength
        network = IPv4Address(rawValue: address.rawValue & Subnet.mask(prefixLength))
    }

    /// The subnet of an interface, from its address and netmask. Nil when the mask is not a run
    /// of ones followed by a run of zeros.
    public init?(address: IPv4Address, netmask: IPv4Address) {
        let prefix = (~netmask.rawValue).leadingZeroBitCount
        guard Subnet.mask(prefix) == netmask.rawValue else { return nil }
        self.init(address: address, prefixLength: prefix)
    }

    /// Reads `a.b.c.d/n`. A bare address is read as a single host (`/32`).
    public init?(_ text: String) {
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        guard let first = parts.first, let address = IPv4Address(String(first)) else { return nil }
        switch parts.count {
        case 1:
            self.init(address: address, prefixLength: 32)
        case 2:
            let digits = parts[1].utf8
            guard (1...2).contains(digits.count),
                  digits.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }),
                  let prefix = Int(parts[1])
            else { return nil }
            self.init(address: address, prefixLength: prefix)
        default:
            return nil
        }
    }

    private static func mask(_ prefixLength: Int) -> UInt32 {
        prefixLength == 0 ? 0 : UInt32.max << UInt32(32 - prefixLength)
    }

    public var netmask: IPv4Address {
        IPv4Address(rawValue: Subnet.mask(prefixLength))
    }

    /// The last address of the block, with all host bits one.
    public var broadcast: IPv4Address {
        IPv4Address(rawValue: network.rawValue | ~Subnet.mask(prefixLength))
    }

    /// Every address of the block, network and broadcast address included.
    public var range: ClosedRange<IPv4Address> {
        network...broadcast
    }

    /// The addresses a device can have. The network and broadcast address are left out, except
    /// in a /31 (a point-to-point link uses both) and a /32 (the one address is the host).
    public var hostRange: ClosedRange<IPv4Address> {
        guard prefixLength < 31 else { return range }
        return IPv4Address(rawValue: network.rawValue + 1)...IPv4Address(rawValue: broadcast.rawValue - 1)
    }

    /// The number of addresses in `hostRange`.
    public var hostCount: Int {
        Int(hostRange.upperBound.rawValue - hostRange.lowerBound.rawValue) + 1
    }

    public func contains(_ address: IPv4Address) -> Bool {
        range.contains(address)
    }

    /// Every host address in ascending order. Throws instead of building the list when the
    /// subnet holds more than `limit` hosts.
    public func hosts(limit: Int = Subnet.defaultHostLimit) throws(SubnetError) -> [IPv4Address] {
        let count = hostCount
        guard count <= limit else { throw .tooManyHosts(count: count, limit: limit) }
        let bounds = hostRange
        return (bounds.lowerBound.rawValue...bounds.upperBound.rawValue).map(IPv4Address.init(rawValue:))
    }

    public var description: String {
        "\(network)/\(prefixLength)"
    }
}
