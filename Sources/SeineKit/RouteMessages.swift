import Darwin

/// One record from the kernel's routing table, as the route sysctls return it: a fixed header
/// followed by the socket addresses the header says are present.
struct RouteMessage: Equatable, Sendable {
    /// The `RTF_` flags of the route.
    var flags: Int32
    /// The index of the interface the route uses.
    var interfaceIndex: Int
    /// The raw bytes of each address that is present, keyed by its `RTA_` bit.
    var addresses: [Int32: [UInt8]]

    /// The IPv4 address in one of the socket addresses. Nil when that address is absent or of
    /// another family.
    func ipv4(_ kind: Int32) -> IPv4Address? {
        guard let bytes = addresses[kind], bytes.count >= 8, Int32(bytes[1]) == AF_INET else { return nil }
        return IPv4Address(networkBytes: bytes[4..<8])
    }
}

/// Reads the buffer a route sysctl fills. Pure: it only looks at the bytes it is given, and
/// never reads past them, whatever lengths the records claim.
enum RouteMessages {
    /// The number of address slots a record can carry (`RTAX_MAX`).
    private static let addressSlots: Int32 = 8

    static func parse(_ buffer: [UInt8]) -> [RouteMessage] {
        let headerSize = MemoryLayout<rt_msghdr>.size
        var messages: [RouteMessage] = []
        var offset = 0
        while offset + headerSize <= buffer.count {
            let header = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: rt_msghdr.self) }
            let length = Int(header.rtm_msglen)
            // A record that claims to be shorter than its own header, or to run past the end,
            // means the rest cannot be trusted.
            guard length >= headerSize, offset + length <= buffer.count else { break }
            if Int32(header.rtm_version) == RTM_VERSION {
                let addresses = addresses(in: buffer[(offset + headerSize)..<(offset + length)], present: header.rtm_addrs)
                messages.append(RouteMessage(flags: header.rtm_flags, interfaceIndex: Int(header.rtm_index), addresses: addresses))
            }
            offset += length
        }
        return messages
    }

    /// Splits the tail of a record into its socket addresses. They follow each other in the
    /// order of their `RTA_` bits, each padded to a multiple of four bytes; an address of
    /// length zero still takes four.
    private static func addresses(in tail: ArraySlice<UInt8>, present: Int32) -> [Int32: [UInt8]] {
        var found: [Int32: [UInt8]] = [:]
        var cursor = tail.startIndex
        for slot in 0..<addressSlots {
            let bit = Int32(1) << slot
            guard present & bit != 0 else { continue }
            guard cursor < tail.endIndex else { break }
            let length = Int(tail[cursor])
            // An address that claims to run past its record is damaged, and so is what follows.
            guard cursor + length <= tail.endIndex else { break }
            found[bit] = Array(tail[cursor..<(cursor + length)])
            cursor += length == 0 ? 4 : (length + 3) & ~3
        }
        return found
    }
}

/// What the kernel knows about one neighbour on the local network.
struct ARPEntry: Equatable, Sendable {
    var address: IPv4Address
    /// Nil while the kernel is still asking who has the address ("incomplete").
    var mac: MACAddress?
    var interfaceIndex: Int
}

/// Reads neighbours and default gateways out of routing table records.
enum RouteTables {
    /// The neighbours in a dump of link-layer routes (`RTF_LLINFO`). Each record has the IP
    /// address as destination and a link-level address as gateway, which holds the MAC address
    /// once the neighbour has answered.
    static func neighbours(in buffer: [UInt8]) -> [ARPEntry] {
        RouteMessages.parse(buffer).compactMap { message in
            guard message.flags & RTF_LLINFO != 0, let address = message.ipv4(RTA_DST) else { return nil }
            let mac = message.addresses[RTA_GATEWAY].flatMap(linkAddress)
            return ARPEntry(address: address, mac: mac, interfaceIndex: message.interfaceIndex)
        }
    }

    /// The default gateway per interface index, from a dump of gateway routes (`RTF_GATEWAY`).
    /// A default route is the one to `0.0.0.0` with an empty mask. When an interface has
    /// several, the first one listed is kept.
    static func defaultGateways(in buffer: [UInt8]) -> [Int: IPv4Address] {
        var gateways: [Int: IPv4Address] = [:]
        for message in RouteMessages.parse(buffer) {
            guard message.flags & RTF_GATEWAY != 0, message.flags & RTF_UP != 0,
                  message.ipv4(RTA_DST) == IPv4Address(rawValue: 0),
                  message.addresses[RTA_NETMASK, default: []].dropFirst(4).allSatisfy({ $0 == 0 }),
                  let gateway = message.ipv4(RTA_GATEWAY),
                  gateways[message.interfaceIndex] == nil
            else { continue }
            gateways[message.interfaceIndex] = gateway
        }
        return gateways
    }

    /// The MAC address in a link-level socket address (`sockaddr_dl`): eight fixed bytes, then
    /// the interface name, then the address. Nil when it holds no six-byte address.
    static func linkAddress(_ bytes: [UInt8]) -> MACAddress? {
        guard bytes.count >= 8, Int32(bytes[1]) == AF_LINK else { return nil }
        let nameLength = Int(bytes[5])
        let addressLength = Int(bytes[6])
        guard addressLength == 6, bytes.count >= 8 + nameLength + 6 else { return nil }
        return MACAddress(bytes: bytes[(8 + nameLength)..<(8 + nameLength + 6)])
    }
}

/// Why something could not be read from the system.
enum SystemReadError: Error, Equatable, Sendable {
    /// A system call failed with this `errno` value.
    case failed(code: Int32)
}

/// Fetches routing table dumps from the kernel. Needs no special rights.
enum RouteSysctl {
    /// The IPv4 routes that have all of `flags` set, in routing socket format.
    static func dump(flags: Int32) -> Result<[UInt8], SystemReadError> {
        var name: [Int32] = [CTL_NET, PF_ROUTE, 0, AF_INET, NET_RT_FLAGS, flags]
        // The table can grow between asking for its size and reading it. Then the read fails
        // with ENOMEM and is tried again with the new size.
        for _ in 0..<4 {
            var needed = 0
            guard sysctl(&name, UInt32(name.count), nil, &needed, nil, 0) == 0 else { return .failure(.failed(code: errno)) }
            guard needed > 0 else { return .success([]) }
            var buffer = [UInt8](repeating: 0, count: needed + needed / 4 + 512)
            var size = buffer.count
            let status = buffer.withUnsafeMutableBytes { sysctl(&name, UInt32(name.count), $0.baseAddress, &size, nil, 0) }
            if status == 0 { return .success(Array(buffer.prefix(size))) }
            guard errno == ENOMEM else { return .failure(.failed(code: errno)) }
        }
        return .failure(.failed(code: ENOMEM))
    }
}
