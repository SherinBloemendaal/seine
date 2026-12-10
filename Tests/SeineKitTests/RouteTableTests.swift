import Darwin
import Testing
@testable import SeineKit

/// Builds routing table dumps byte by byte, the way the kernel lays them out.
enum RouteBytes {
    /// An IPv4 socket address: length 16, family, port, four address bytes, padding.
    static func inet(_ a: UInt8, _ b: UInt8, _ c: UInt8, _ d: UInt8) -> [UInt8] {
        [16, UInt8(AF_INET), 0, 0, a, b, c, d, 0, 0, 0, 0, 0, 0, 0, 0]
    }

    /// A link-level socket address: eight fixed bytes, the interface name, the hardware address.
    static func link(index: UInt16, name: String = "", mac: [UInt8]) -> [UInt8] {
        let nameBytes = Array(name.utf8)
        var bytes: [UInt8] = [0, UInt8(AF_LINK), UInt8(index & 0xFF), UInt8(index >> 8), 6, UInt8(nameBytes.count), UInt8(mac.count), 0]
        bytes += nameBytes + mac
        // The structure is never shorter than twenty bytes.
        while bytes.count < 20 { bytes.append(0) }
        bytes[0] = UInt8(bytes.count)
        return bytes
    }

    /// One record: the header, then each address padded to a multiple of four bytes.
    static func message(flags: Int32, index: UInt16, addresses: [(Int32, [UInt8])], version: Int32 = RTM_VERSION) -> [UInt8] {
        var tail: [UInt8] = []
        var present: Int32 = 0
        for (kind, bytes) in addresses.sorted(by: { $0.0 < $1.0 }) {
            present |= kind
            tail += bytes
            if bytes.isEmpty { tail += [0, 0, 0, 0] }
            while !tail.count.isMultiple(of: 4) { tail.append(0) }
        }
        var header = rt_msghdr()
        header.rtm_msglen = UInt16(MemoryLayout<rt_msghdr>.size + tail.count)
        header.rtm_version = UInt8(version)
        header.rtm_type = UInt8(RTM_GET)
        header.rtm_index = index
        header.rtm_flags = flags
        header.rtm_addrs = present
        return withUnsafeBytes(of: header) { Array($0) } + tail
    }

    static func neighbour(_ address: [UInt8], index: UInt16, mac: [UInt8]) -> [UInt8] {
        message(flags: RTF_UP | RTF_HOST | RTF_LLINFO, index: index, addresses: [(RTA_DST, address), (RTA_GATEWAY, link(index: index, mac: mac))])
    }
}

@Suite("Routing table records")
struct RouteTableTests {
    @Test("the ARP table is read: complete entries, incomplete entries and odd lengths")
    func neighbours() throws {
        let buffer = RouteBytes.neighbour(RouteBytes.inet(192, 168, 1, 1), index: 12, mac: [0xA4, 0x83, 0xE7, 1, 2, 3])
            // No hardware address yet: the kernel is still asking.
            + RouteBytes.neighbour(RouteBytes.inet(192, 168, 1, 50), index: 12, mac: [])
            // A link address that carries the interface name before the hardware address.
            + RouteBytes.message(flags: RTF_UP | RTF_HOST | RTF_LLINFO, index: 4, addresses: [
                (RTA_DST, RouteBytes.inet(192, 168, 1, 7)),
                (RTA_GATEWAY, RouteBytes.link(index: 4, name: "en0", mac: [0xDA, 0xA1, 0x19, 4, 5, 6])),
            ])
            + RouteBytes.neighbour(RouteBytes.inet(192, 168, 1, 255), index: 12, mac: [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF])

        let entries = RouteTables.neighbours(in: buffer)
        #expect(entries == [
            ARPEntry(address: IPv4Address(192, 168, 1, 1), mac: MACAddress("a4:83:e7:01:02:03"), interfaceIndex: 12),
            ARPEntry(address: IPv4Address(192, 168, 1, 50), mac: nil, interfaceIndex: 12),
            ARPEntry(address: IPv4Address(192, 168, 1, 7), mac: MACAddress("da:a1:19:04:05:06"), interfaceIndex: 4),
            ARPEntry(address: IPv4Address(192, 168, 1, 255), mac: MACAddress("ff:ff:ff:ff:ff:ff"), interfaceIndex: 12),
        ])
    }

    @Test("records that are not neighbours are left out")
    func skipsOthers() {
        let buffer =
            // A route without the link-layer flag.
            RouteBytes.message(flags: RTF_UP | RTF_GATEWAY, index: 12, addresses: [
                (RTA_DST, RouteBytes.inet(0, 0, 0, 0)), (RTA_GATEWAY, RouteBytes.inet(192, 168, 1, 1)),
            ])
            // A record of another version of the format.
            + RouteBytes.message(flags: RTF_LLINFO, index: 12, addresses: [
                (RTA_DST, RouteBytes.inet(192, 168, 1, 9)), (RTA_GATEWAY, RouteBytes.link(index: 12, mac: [2, 0, 0, 0, 0, 9])),
            ], version: RTM_VERSION + 1)
            // A neighbour without a destination.
            + RouteBytes.message(flags: RTF_LLINFO, index: 12, addresses: [(RTA_GATEWAY, RouteBytes.link(index: 12, mac: [2, 0, 0, 0, 0, 9]))])
            + RouteBytes.neighbour(RouteBytes.inet(192, 168, 1, 3), index: 12, mac: [2, 0, 0, 0, 0, 3])
        #expect(RouteTables.neighbours(in: buffer).map(\.address) == [IPv4Address(192, 168, 1, 3)])
    }

    @Test("a damaged buffer never reads out of bounds and keeps what came before the damage")
    func damaged() {
        let good = RouteBytes.neighbour(RouteBytes.inet(10, 0, 0, 1), index: 1, mac: [2, 0, 0, 0, 0, 1])
        let second = RouteBytes.neighbour(RouteBytes.inet(10, 0, 0, 2), index: 1, mac: [2, 0, 0, 0, 0, 2])
        #expect(RouteTables.neighbours(in: []).isEmpty)
        #expect(RouteTables.neighbours(in: [1, 2, 3]).isEmpty)
        // Every possible cut of two records: never a crash, and the first survives once it is whole.
        for cut in 0...(good.count + second.count) {
            let entries = RouteTables.neighbours(in: Array((good + second).prefix(cut)))
            #expect(entries.count == (cut < good.count ? 0 : cut < good.count + second.count ? 1 : 2))
        }
        // A record that claims a length of zero, or less than its own header.
        var zero = good
        zero[0] = 0
        zero[1] = 0
        #expect(RouteTables.neighbours(in: zero + second).isEmpty)
        var tiny = good
        tiny[0] = 8
        tiny[1] = 0
        #expect(RouteTables.neighbours(in: good + tiny + second).count == 1)
        // An address that claims to be longer than the record that holds it.
        var long = good
        long[MemoryLayout<rt_msghdr>.size + 16] = 200
        #expect(RouteTables.neighbours(in: long + second).map(\.address) == [IPv4Address(10, 0, 0, 1), IPv4Address(10, 0, 0, 2)])
        #expect(RouteTables.neighbours(in: long + second).first?.mac == nil)
    }

    @Test("a link address gives its hardware address only when it has six bytes of it")
    func linkAddress() throws {
        #expect(RouteTables.linkAddress(RouteBytes.link(index: 1, mac: [1, 2, 3, 4, 5, 6])) == MACAddress(bytes: [1, 2, 3, 4, 5, 6]))
        #expect(RouteTables.linkAddress(RouteBytes.link(index: 1, name: "bridge100", mac: [1, 2, 3, 4, 5, 6])) == MACAddress(bytes: [1, 2, 3, 4, 5, 6]))
        #expect(RouteTables.linkAddress(RouteBytes.link(index: 1, mac: [])) == nil)
        #expect(RouteTables.linkAddress(RouteBytes.link(index: 1, mac: [1, 2, 3, 4, 5, 6, 7, 8])) == nil)
        #expect(RouteTables.linkAddress(RouteBytes.inet(1, 2, 3, 4)) == nil)
        // Claims six bytes of address after a name that leaves no room for them.
        #expect(RouteTables.linkAddress([12, UInt8(AF_LINK), 1, 0, 6, 3, 6, 0, 101, 110, 48, 1]) == nil)
        #expect(RouteTables.linkAddress([]) == nil)
    }

    @Test("default gateways are read per interface")
    func gateways() {
        let buffer =
            // The default route of interface 12. Its mask has length zero, as the kernel writes it.
            RouteBytes.message(flags: RTF_UP | RTF_GATEWAY | RTF_STATIC, index: 12, addresses: [
                (RTA_DST, RouteBytes.inet(0, 0, 0, 0)), (RTA_GATEWAY, RouteBytes.inet(192, 168, 1, 1)), (RTA_NETMASK, []),
            ])
            // A second default on the same interface: the first is kept.
            + RouteBytes.message(flags: RTF_UP | RTF_GATEWAY, index: 12, addresses: [
                (RTA_DST, RouteBytes.inet(0, 0, 0, 0)), (RTA_GATEWAY, RouteBytes.inet(192, 168, 1, 254)),
            ])
            // The default route of another interface, with a full zero mask.
            + RouteBytes.message(flags: RTF_UP | RTF_GATEWAY | RTF_IFSCOPE, index: 15, addresses: [
                (RTA_DST, RouteBytes.inet(0, 0, 0, 0)), (RTA_GATEWAY, RouteBytes.inet(10, 0, 0, 1)), (RTA_NETMASK, RouteBytes.inet(0, 0, 0, 0)),
            ])
            // A route to one network through a gateway: not a default.
            + RouteBytes.message(flags: RTF_UP | RTF_GATEWAY, index: 16, addresses: [
                (RTA_DST, RouteBytes.inet(172, 16, 0, 0)), (RTA_GATEWAY, RouteBytes.inet(10, 9, 9, 9)), (RTA_NETMASK, RouteBytes.inet(255, 255, 0, 0)),
            ])
            // A default route that is down.
            + RouteBytes.message(flags: RTF_GATEWAY, index: 17, addresses: [
                (RTA_DST, RouteBytes.inet(0, 0, 0, 0)), (RTA_GATEWAY, RouteBytes.inet(10, 7, 7, 7)),
            ])
            // A default route whose gateway is an interface, not an address.
            + RouteBytes.message(flags: RTF_UP | RTF_GATEWAY, index: 18, addresses: [
                (RTA_DST, RouteBytes.inet(0, 0, 0, 0)), (RTA_GATEWAY, RouteBytes.link(index: 18, mac: [])),
            ])
        #expect(RouteTables.defaultGateways(in: buffer) == [12: IPv4Address(192, 168, 1, 1), 15: IPv4Address(10, 0, 0, 1)])
        #expect(RouteTables.defaultGateways(in: []).isEmpty)
    }

    @Test("a netmask that the kernel shortened is filled up with zeros")
    func shortenedMask() {
        #expect(SystemInterfaces.maskBytes(RouteBytes.inet(255, 255, 255, 0)) == [255, 255, 255, 0])
        #expect(SystemInterfaces.maskBytes([7, 0, 0, 0, 255, 255, 255]) == [255, 255, 255, 0])
        #expect(SystemInterfaces.maskBytes([5, 0, 0, 0, 255]) == [255, 0, 0, 0])
        #expect(SystemInterfaces.maskBytes([0]) == [0, 0, 0, 0])
        #expect(SystemInterfaces.maskBytes([]) == [0, 0, 0, 0])
    }

    @Test("the placeholder the system gives when it withholds hardware addresses is not an address")
    func withheldHardwareAddress() {
        #expect(SystemInterfaces.hardwareAddress(RouteBytes.link(index: 4, name: "en0", mac: [2, 0, 0, 0, 0, 0])) == nil)
        #expect(SystemInterfaces.hardwareAddress(RouteBytes.link(index: 4, name: "en0", mac: [2, 0, 0, 0, 0, 1])) == MACAddress(bytes: [2, 0, 0, 0, 0, 1]))
        #expect(SystemInterfaces.hardwareAddress(RouteBytes.link(index: 4, name: "en0", mac: [])) == nil)
    }
}
