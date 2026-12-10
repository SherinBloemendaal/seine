import Darwin
import Testing
@testable import SeineKit

@Suite("Network details")
struct NetworkDetailsTests {
    static func interface(_ name: String = "en0", address: String = "192.168.1.20", prefix: Int = 24, gateway: IPv4Address? = IPv4Address(192, 168, 1, 1)) throws -> NetworkInterface {
        let own = try #require(IPv4Address(address))
        let subnet = try #require(Subnet(address: own, prefixLength: prefix))
        return NetworkInterface(
            name: name,
            address: own,
            netmask: subnet.netmask,
            subnet: subnet,
            macAddress: MACAddress("a4:83:e7:01:02:03"),
            gateway: gateway
        )
    }

    @Test("everything the three sources know ends up in the details")
    func complete() async throws {
        let facts = InterfaceFacts(
            kind: .wifi,
            hardwarePortName: "Wi-Fi",
            ipv6Addresses: ["fe80::1c2a:3bff:fe4c:5d6e%en0", "2001:db8::20"],
            mtu: 1500,
            linkSpeed: 866_000_000,
            wifi: WiFiFacts(ssid: "Thuis")
        )
        let dns = DNSConfiguration(servers: ["192.168.1.1", "9.9.9.9"], searchDomains: ["lan"])
        let details = await LocalNetwork.details(
            for: try Self.interface(),
            facts: FakeInterfaceFacts(facts: ["en0": facts, "en1": InterfaceFacts(kind: .ethernet)]),
            dns: FakeDNSConfiguration(configuration: dns)
        )
        #expect(details == NetworkDetails(
            interfaceName: "en0",
            kind: .wifi,
            hardwarePortName: "Wi-Fi",
            address: IPv4Address(192, 168, 1, 20),
            netmask: IPv4Address(255, 255, 255, 0),
            subnet: Subnet("192.168.1.0/24"),
            broadcast: IPv4Address(192, 168, 1, 255),
            gateway: IPv4Address(192, 168, 1, 1),
            macAddress: MACAddress("a4:83:e7:01:02:03"),
            dnsServers: ["192.168.1.1", "9.9.9.9"],
            searchDomains: ["lan"],
            ipv6Addresses: ["fe80::1c2a:3bff:fe4c:5d6e%en0", "2001:db8::20"],
            mtu: 1500,
            linkSpeed: 866_000_000,
            wifiSSID: "Thuis"
        ))
    }

    @Test("what is unknown stays empty, and the rest is still given")
    func sparse() async throws {
        let details = await LocalNetwork.details(
            for: try Self.interface("bridge100", address: "10.9.8.7", prefix: 23, gateway: nil),
            facts: FakeInterfaceFacts(),
            dns: FakeDNSConfiguration()
        )
        #expect(details.interfaceName == "bridge100")
        #expect(details.kind == nil)
        #expect(details.hardwarePortName == nil)
        #expect(details.address == IPv4Address(10, 9, 8, 7))
        #expect(details.netmask == IPv4Address(255, 255, 254, 0))
        #expect(details.subnet?.description == "10.9.8.0/23")
        #expect(details.broadcast == IPv4Address(10, 9, 9, 255))
        #expect(details.gateway == nil)
        #expect(details.dnsServers.isEmpty)
        #expect(details.searchDomains.isEmpty)
        #expect(details.ipv6Addresses.isEmpty)
        #expect(details.mtu == nil)
        #expect(details.linkSpeed == nil)
        #expect(details.wifiSSID == nil)
    }

    @Test("a subnet too small for a broadcast address has none", arguments: [(30, true), (31, false), (32, false)])
    func broadcast(prefix: Int, hasBroadcast: Bool) async throws {
        let details = NetworkDetails(interface: try Self.interface(prefix: prefix), facts: InterfaceFacts(), dns: DNSConfiguration())
        #expect((details.broadcast != nil) == hasBroadcast)
    }

    /// One record of the interface table: the fixed header of an interface, with the fields
    /// that matter filled in.
    static func record(type: Int32, mtu: UInt32, baudrate: UInt64) -> [UInt8] {
        var header = if_msghdr2()
        header.ifm_msglen = UInt16(MemoryLayout<if_msghdr2>.size)
        header.ifm_version = UInt8(RTM_VERSION)
        header.ifm_type = UInt8(type)
        header.ifm_data.ifi_mtu = mtu
        header.ifm_data.ifi_baudrate = baudrate
        return withUnsafeBytes(of: header) { Array($0) }
    }

    @Test("MTU and speed are read from the interface record, zero meaning unknown")
    func linkTable() {
        let address: [UInt8] = [8, 0, UInt8(RTM_VERSION), UInt8(RTM_NEWADDR), 0, 0, 0, 0]
        let fast = address + Self.record(type: RTM_IFINFO2, mtu: 9000, baudrate: 10_000_000_000)
        #expect(InterfaceTable.link(in: fast) == InterfaceTable.Link(mtu: 9000, bitsPerSecond: 10_000_000_000))
        let unknown = Self.record(type: RTM_IFINFO2, mtu: 0, baudrate: 0)
        #expect(InterfaceTable.link(in: unknown) == InterfaceTable.Link(mtu: nil, bitsPerSecond: nil))
        // No interface record at all.
        #expect(InterfaceTable.link(in: address) == nil)
        #expect(InterfaceTable.link(in: []) == nil)
    }

    @Test("a damaged interface table is refused without reading past its end")
    func damagedTable() {
        let whole = Self.record(type: RTM_IFINFO2, mtu: 1500, baudrate: 1_000_000_000)
        for length in 0..<whole.count {
            #expect(InterfaceTable.link(in: Array(whole.prefix(length))) == nil)
        }
        // A record that claims to be shorter than its own header, and one of length zero.
        var short = whole
        short[0] = 16
        short[1] = 0
        #expect(InterfaceTable.link(in: short) == nil)
        #expect(InterfaceTable.link(in: [0, 0, 5, 18, 0, 0, 0, 0]) == nil)
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<1000 {
            _ = InterfaceTable.link(in: (0..<Int.random(in: 0...300, using: &generator)).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
        }
    }
}
