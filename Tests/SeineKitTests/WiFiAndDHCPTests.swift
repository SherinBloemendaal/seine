import CoreWLAN
import Foundation
import Testing
@testable import SeineKit

@Suite("Wi-Fi and DHCP details")
struct WiFiAndDHCPTests {
    @Test("what the radio and the lease know ends up in the details")
    func details() async throws {
        let subnet = try #require(Subnet(address: IPv4Address(192, 168, 1, 20), prefixLength: 24))
        let interface = NetworkInterface(name: "en0", address: IPv4Address(192, 168, 1, 20), netmask: subnet.netmask, subnet: subnet, macAddress: nil, gateway: nil)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let facts = InterfaceFacts(
            kind: .wifi,
            wifi: WiFiFacts(ssid: "Thuis", channel: 40, band: .ghz5, channelWidth: 80, rssi: -48, noise: -91, transmitRate: 1814, security: .wpa3Personal),
            dhcp: DHCPLease(serverIdentifier: [192, 168, 1, 1], leaseTime: [0, 1, 0x51, 0x80], leaseStart: start)
        )
        let details = await LocalNetwork.details(for: interface, facts: FakeInterfaceFacts(facts: ["en0": facts]), dns: FakeDNSConfiguration())
        #expect(details.wifiSSID == "Thuis")
        #expect(details.wifiChannel == 40)
        #expect(details.wifiBand == .ghz5)
        #expect(details.wifiChannelWidth == 80)
        #expect(details.wifiRSSI == -48)
        #expect(details.wifiNoise == -91)
        #expect(details.wifiTransmitRate == 1814)
        #expect(details.wifiSecurity == .wpa3Personal)
        #expect(details.dhcpServer == IPv4Address(192, 168, 1, 1))
        #expect(details.dhcpLeaseStart == start)
        #expect(details.dhcpLeaseDuration == .seconds(86400))
    }

    @Test("an interface without radio and without lease has none of it")
    func none() async throws {
        let subnet = try #require(Subnet(address: IPv4Address(192, 168, 1, 20), prefixLength: 24))
        let interface = NetworkInterface(name: "en5", address: IPv4Address(192, 168, 1, 20), netmask: subnet.netmask, subnet: subnet, macAddress: nil, gateway: nil)
        let details = await LocalNetwork.details(for: interface, facts: FakeInterfaceFacts(), dns: FakeDNSConfiguration())
        #expect(details.wifiChannel == nil)
        #expect(details.wifiBand == nil)
        #expect(details.wifiChannelWidth == nil)
        #expect(details.wifiRSSI == nil)
        #expect(details.wifiNoise == nil)
        #expect(details.wifiTransmitRate == nil)
        #expect(details.wifiSecurity == nil)
        #expect(details.dhcpServer == nil)
        #expect(details.dhcpLeaseStart == nil)
        #expect(details.dhcpLeaseDuration == nil)
    }

    @Test("the DHCP options as the system keeps them")
    func lease() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        // Ninety days, as a real router gave it: 0x0076A700 seconds.
        let lease = try #require(DHCPLease(serverIdentifier: [10, 20, 0, 1], leaseTime: [0, 118, 167, 0], leaseStart: start))
        #expect(lease.server == IPv4Address(10, 20, 0, 1))
        #expect(lease.leaseDuration == .seconds(7_776_000))
        #expect(lease.leaseStart == start)
        // The longest lease there is ("for ever") fits.
        #expect(DHCPLease(serverIdentifier: nil, leaseTime: [0xFF, 0xFF, 0xFF, 0xFF], leaseStart: nil)?.leaseDuration == .seconds(4_294_967_295))
        #expect(DHCPLease(serverIdentifier: nil, leaseTime: [0, 0, 0, 0], leaseStart: nil)?.leaseDuration == .zero)
    }

    @Test("a damaged option gives nil for its field and leaves the others alone", arguments: [
        [], [10, 20, 0], [10, 20, 0, 1, 9], [UInt8](repeating: 1, count: 64),
    ] as [[UInt8]])
    func damaged(bytes: [UInt8]) throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let lease = try #require(DHCPLease(serverIdentifier: bytes, leaseTime: bytes, leaseStart: start))
        #expect(lease.server == nil)
        #expect(lease.leaseDuration == nil)
        #expect(lease.leaseStart == start)
        let half = try #require(DHCPLease(serverIdentifier: [10, 20, 0, 1], leaseTime: bytes, leaseStart: nil))
        #expect(half.server == IPv4Address(10, 20, 0, 1))
        #expect(half.leaseDuration == nil)
        // Nothing usable at all is no lease.
        #expect(DHCPLease(serverIdentifier: bytes, leaseTime: bytes, leaseStart: nil) == nil)
    }

    @Test("no options at all is no lease")
    func noLease() {
        #expect(DHCPLease(serverIdentifier: nil, leaseTime: nil, leaseStart: nil) == nil)
    }

    @Test("the bands and widths of the radio")
    func radio() {
        #expect(WiFiBand(.band2GHz) == .ghz2)
        #expect(WiFiBand(.band5GHz) == .ghz5)
        #expect(WiFiBand(.band6GHz) == .ghz6)
        #expect(WiFiBand(.bandUnknown) == nil)
        #expect(WiFiFacts.megahertz(.width20MHz) == 20)
        #expect(WiFiFacts.megahertz(.width40MHz) == 40)
        #expect(WiFiFacts.megahertz(.width80MHz) == 80)
        #expect(WiFiFacts.megahertz(.width160MHz) == 160)
        #expect(WiFiFacts.megahertz(.widthUnknown) == nil)
    }

    @Test("the kinds of protection the system tells apart", arguments: [
        (CWSecurity.none, WiFiSecurity.open),
        (.WEP, .wep), (.dynamicWEP, .wep),
        (.wpaPersonal, .wpaPersonal), (.wpaPersonalMixed, .wpaPersonal),
        (.wpa2Personal, .wpa2Personal), (.wpa3Transition, .wpa2Personal),
        (.wpa3Personal, .wpa3Personal),
        (.wpaEnterprise, .wpaEnterprise), (.wpaEnterpriseMixed, .wpaEnterprise),
        (.wpa2Enterprise, .wpa2Enterprise), (.wpa3Enterprise, .wpa3Enterprise),
        (.OWE, .owe), (.oweTransition, .owe),
        (.personal, .unknown), (.enterprise, .unknown), (.unknown, .unknown),
    ])
    func security(system: CWSecurity, expected: WiFiSecurity) {
        #expect(WiFiSecurity(system) == expected)
    }

    @Test("the lease of the loopback interface, which has none, reads as nil from the real system")
    func realLease() {
        #expect(SystemInterfaceFacts.dhcpLease(of: "lo0") == nil)
        #expect(SystemInterfaceFacts.dhcpLease(of: "seine-none9") == nil)
    }
}
