import Foundation
import Testing
@testable import SeineKit

@Suite("Sorting devices")
struct DeviceSortingTests {
    static let day = Date(timeIntervalSince1970: 1_800_000_000)

    static func device(_ address: String, hostname: String? = nil, vendor: Vendor? = nil, service: String? = nil) throws -> Device {
        Device(
            address: try #require(IPv4Address(address)),
            vendor: vendor,
            hostname: hostname,
            services: service.map { [BonjourService(type: "_http._tcp", name: $0)] } ?? [],
            firstSeen: day,
            lastSeen: day
        )
    }

    @Test("by address is by number")
    func byAddress() throws {
        let devices = try ["192.168.1.10", "192.168.1.9", "10.0.0.200", "192.168.1.100", "192.168.0.255"].map { try Self.device($0) }
        #expect(devices.sorted(by: .address).map(\.address.description) == [
            "10.0.0.200", "192.168.0.255", "192.168.1.9", "192.168.1.10", "192.168.1.100",
        ])
    }

    @Test("by name sorts like Finder, nameless devices last and by address")
    func byName() throws {
        let devices = [
            try Self.device("10.0.0.9"),
            try Self.device("10.0.0.2", hostname: "printer10.lan"),
            try Self.device("10.0.0.3", hostname: "Printer2.lan"),
            try Self.device("10.0.0.4", hostname: "apple-tv.lan"),
            try Self.device("10.0.0.5"),
            try Self.device("10.0.0.6", service: "Zolder"),
            try Self.device("10.0.0.8", hostname: "apple-tv.lan"),
        ]
        #expect(devices.sorted(by: .name).map(\.address.description) == [
            "10.0.0.4", "10.0.0.8", "10.0.0.3", "10.0.0.2", "10.0.0.6", "10.0.0.5", "10.0.0.9",
        ])
    }

    @Test("by vendor: named ones by name, then private addresses, then unknown, each by address")
    func byVendor() throws {
        let devices = [
            try Self.device("10.0.0.7"),
            try Self.device("10.0.0.6", vendor: .privateAddress),
            try Self.device("10.0.0.5", vendor: .named("Sonos, Inc.")),
            try Self.device("10.0.0.4", vendor: .named("apple, Inc.")),
            try Self.device("10.0.0.3", vendor: .named("Apple, Inc.")),
            try Self.device("10.0.0.2", vendor: .privateAddress),
            try Self.device("10.0.0.1"),
            try Self.device("10.0.0.20", vendor: .named("Apple, Inc.")),
        ]
        let sorted = devices.sorted(by: .vendor).map(\.address.description)
        #expect(Set(sorted.prefix(3)) == ["10.0.0.3", "10.0.0.4", "10.0.0.20"])
        #expect(sorted.firstIndex(of: "10.0.0.3").map { $0 < (sorted.firstIndex(of: "10.0.0.20") ?? 0) } == true)
        #expect(Array(sorted.dropFirst(3)) == ["10.0.0.5", "10.0.0.2", "10.0.0.6", "10.0.0.1", "10.0.0.7"])
    }

    @Test("sorting an empty list, and every order keeps every device")
    func complete() throws {
        #expect([Device]().sorted(by: .name).isEmpty)
        let devices = try (1...40).map { try Self.device("10.0.0.\($0)", hostname: $0.isMultiple(of: 3) ? "host\($0 % 7)" : nil, vendor: $0.isMultiple(of: 2) ? .named("V\($0 % 5)") : nil) }
        for order in DeviceOrder.allCases {
            #expect(Set(devices.shuffled().sorted(by: order)) == Set(devices))
            // The same devices in another starting order end up in the same order.
            #expect(devices.shuffled().sorted(by: order) == devices.sorted(by: order))
        }
    }
}

@Suite("The port list")
struct PortTests {
    @Test("the default list is about 25 ports, ascending, without doubles")
    func shape() {
        let ports = PortService.common.map(\.port)
        #expect((20...30).contains(ports.count))
        #expect(ports == ports.sorted())
        #expect(Set(ports).count == ports.count)
        #expect(PortService.common.allSatisfy { !$0.name.isEmpty && $0.name == $0.name.lowercased() })
        #expect(ScanOptions().ports == PortService.common)
    }

    @Test("the services people look for are in it", arguments: [
        (22, "ssh"), (80, "http"), (443, "https"), (445, "smb"), (548, "afp"), (3389, "rdp"), (5900, "vnc"),
        (631, "ipp"), (515, "printer"), (7000, "airplay"), (1883, "mqtt"), (21, "ftp"), (23, "telnet"), (53, "dns"),
    ])
    func names(port: Int, name: String) {
        #expect(PortService.common.contains(PortService(port: UInt16(port), name: name)))
        #expect(PortService(port: UInt16(port)).name == name)
    }

    @Test("a port outside the list has no name")
    func unknown() {
        #expect(PortService(port: 12_345).name.isEmpty)
        #expect(PortService(port: 12_345).id == 12_345)
    }
}
