import Testing
@testable import SeineKit

@Suite("IPv4 addresses")
struct IPv4AddressTests {
    @Test("the dotted form is read and printed", arguments: [
        ("0.0.0.0", UInt32(0)),
        ("192.168.1.10", 0xC0A8_010A),
        ("10.0.0.1", 0x0A00_0001),
        ("255.255.255.255", UInt32.max),
    ])
    func parsesAndPrints(text: String, value: UInt32) throws {
        let address = try #require(IPv4Address(text))
        #expect(address.rawValue == value)
        #expect(address.description == text)
        #expect(IPv4Address(rawValue: value) == address)
    }

    @Test("anything that is not four plain decimal octets is refused", arguments: [
        "", "1.2.3", "1.2.3.4.5", "1.2.3.", ".1.2.3", "1..2.3", "256.1.1.1", "1.2.3.1000",
        "1.2.3.-4", "1.2.3.+4", "1.2.3.4 ", " 1.2.3.4", "a.b.c.d", "1.2.3.0x4", "01.2.3.4", "1.2.3.04",
        "1,2,3,4", "192.168.1.1/24",
    ])
    func refuses(text: String) {
        #expect(IPv4Address(text) == nil)
    }

    @Test("octets, the octet initialiser and network bytes agree")
    func octets() {
        let address = IPv4Address(172, 16, 254, 3)
        #expect(address.octets == [172, 16, 254, 3])
        #expect(address.description == "172.16.254.3")
        #expect(IPv4Address(networkBytes: [172, 16, 254, 3]) == address)
        #expect(IPv4Address(networkBytes: [172, 16, 254, 3, 9, 9]) == address)
        #expect(IPv4Address(networkBytes: [172, 16, 254]) == nil)
    }

    @Test("addresses order by number, not by text")
    func ordering() throws {
        let nine = try #require(IPv4Address("192.168.1.9"))
        let ten = try #require(IPv4Address("192.168.1.10"))
        #expect(nine < ten)
        #expect("192.168.1.9" > "192.168.1.10")
    }
}

@Suite("Subnets")
struct SubnetTests {
    @Test("CIDR text is read, host bits are dropped, and it prints as the network", arguments: [
        ("192.168.1.0/24", "192.168.1.0/24"),
        ("192.168.1.17/24", "192.168.1.0/24"),
        ("10.20.30.40/8", "10.0.0.0/8"),
        ("10.0.0.5", "10.0.0.5/32"),
        ("172.16.5.130/25", "172.16.5.128/25"),
        ("1.2.3.4/0", "0.0.0.0/0"),
        ("10.0.0.3/31", "10.0.0.2/31"),
    ])
    func parses(text: String, printed: String) throws {
        #expect(try #require(Subnet(text)).description == printed)
    }

    @Test("bad CIDR text is refused", arguments: [
        "", "/24", "192.168.1.0/", "192.168.1.0/33", "192.168.1.0/-1", "192.168.1.0/2 4", "192.168.1.0/24/1",
        "192.168.1/24", "192.168.1.0/abc", "192.168.1.0/024",
    ])
    func refuses(text: String) {
        #expect(Subnet(text) == nil)
    }

    @Test("netmask, broadcast, range and membership")
    func geometry() throws {
        let subnet = try #require(Subnet("192.168.1.77/26"))
        #expect(subnet.network == IPv4Address(192, 168, 1, 64))
        #expect(subnet.prefixLength == 26)
        #expect(subnet.netmask == IPv4Address(255, 255, 255, 192))
        #expect(subnet.broadcast == IPv4Address(192, 168, 1, 127))
        #expect(subnet.range == IPv4Address(192, 168, 1, 64)...IPv4Address(192, 168, 1, 127))
        #expect(subnet.hostRange == IPv4Address(192, 168, 1, 65)...IPv4Address(192, 168, 1, 126))
        #expect(subnet.hostCount == 62)
        #expect(subnet.contains(IPv4Address(192, 168, 1, 64)))
        #expect(subnet.contains(IPv4Address(192, 168, 1, 127)))
        #expect(!subnet.contains(IPv4Address(192, 168, 1, 63)))
        #expect(!subnet.contains(IPv4Address(192, 168, 1, 128)))
    }

    @Test("a subnet is built from an address and a netmask, but not from a mask with holes")
    func fromNetmask() throws {
        let subnet = try #require(Subnet(address: IPv4Address(10, 1, 2, 3), netmask: IPv4Address(255, 255, 252, 0)))
        #expect(subnet.description == "10.1.0.0/22")
        #expect(Subnet(address: IPv4Address(10, 1, 2, 3), netmask: IPv4Address(0, 0, 0, 0))?.prefixLength == 0)
        #expect(Subnet(address: IPv4Address(10, 1, 2, 3), netmask: IPv4Address(255, 255, 255, 255))?.prefixLength == 32)
        #expect(Subnet(address: IPv4Address(10, 1, 2, 3), netmask: IPv4Address(255, 0, 255, 0)) == nil)
        #expect(Subnet(address: IPv4Address(10, 1, 2, 3), netmask: IPv4Address(0, 255, 255, 255)) == nil)
        #expect(Subnet(address: IPv4Address(10, 1, 2, 3), prefixLength: 33) == nil)
        #expect(Subnet(address: IPv4Address(10, 1, 2, 3), prefixLength: -1) == nil)
    }

    @Test("hosts leave out the network and broadcast address")
    func hosts() throws {
        let hosts = try #require(Subnet("192.168.1.0/29")).hosts()
        #expect(hosts.map(\.description) == (1...6).map { "192.168.1.\($0)" })
        let full = try #require(Subnet("10.0.0.0/24")).hosts()
        #expect(full.count == 254)
        #expect(full.first == IPv4Address(10, 0, 0, 1))
        #expect(full.last == IPv4Address(10, 0, 0, 254))
        #expect(full == full.sorted())
    }

    @Test("a /31 uses both addresses and a /32 is its one host")
    func smallest() throws {
        #expect(try #require(Subnet("10.0.0.2/31")).hosts() == [IPv4Address(10, 0, 0, 2), IPv4Address(10, 0, 0, 3)])
        #expect(try #require(Subnet("10.0.0.2/32")).hosts() == [IPv4Address(10, 0, 0, 2)])
        #expect(try #require(Subnet("10.0.0.0/30")).hosts() == [IPv4Address(10, 0, 0, 1), IPv4Address(10, 0, 0, 2)])
    }

    @Test("host counts", arguments: [(32, 1), (31, 2), (30, 2), (24, 254), (16, 65_534), (8, 16_777_214), (0, 4_294_967_294)])
    func counts(prefix: Int, count: Int) throws {
        #expect(try #require(Subnet(address: IPv4Address(10, 0, 0, 0), prefixLength: prefix)).hostCount == count)
    }

    @Test("a /16 is the largest subnet that is enumerated by default")
    func limit() throws {
        let sixteen = try #require(Subnet("10.5.0.0/16"))
        #expect(try sixteen.hosts().count == Subnet.defaultHostLimit)
        let fifteen = try #require(Subnet("10.4.0.0/15"))
        #expect(throws: SubnetError.tooManyHosts(count: 131_070, limit: 65_534)) { try fifteen.hosts() }
        let everything = try #require(Subnet("0.0.0.0/0"))
        #expect(throws: SubnetError.tooManyHosts(count: 4_294_967_294, limit: 65_534)) { try everything.hosts() }
    }

    @Test("the limit can be set per call")
    func customLimit() throws {
        let subnet = try #require(Subnet("10.0.0.0/24"))
        #expect(throws: SubnetError.tooManyHosts(count: 254, limit: 253)) { try subnet.hosts(limit: 253) }
        #expect(try subnet.hosts(limit: 254).count == 254)
    }
}
