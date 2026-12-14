import Foundation
import SeineKit

/// A made-up home network, for screenshots: started with `SEINE_DEMO=1` the app shows these
/// devices instead of the real network, scans nothing and stores nothing. `SEINE_DEMO=details`
/// also opens the details of one device, and `SEINE_DEMO_DARK=1` shows it in the dark appearance.
enum Demo {
    static let isDark = ProcessInfo.processInfo.environment["SEINE_DEMO_DARK"] != nil
    static let mode = ProcessInfo.processInfo.environment["SEINE_DEMO"]
    static var isOn: Bool { mode != nil }
    static var opensDetails: Bool { mode == "details" }

    static let subnet = "192.168.1.0/24"
    static let networkName = "Home"
    /// The device whose details open.
    static let openedID = "00:11:32:5a:c4:19"

    static var interface: NetworkInterface? {
        guard let subnet = Subnet(subnet) else { return nil }
        return NetworkInterface(
            name: "en0",
            address: IPv4Address(192, 168, 1, 24),
            netmask: IPv4Address(255, 255, 255, 0),
            subnet: subnet,
            macAddress: MACAddress("F4:D4:88:6B:21:0E"),
            gateway: IPv4Address(192, 168, 1, 1)
        )
    }

    static func network(now: Date) -> NetworkRecord {
        var record = NetworkRecord(key: subnet, name: networkName, subnet: subnet)
        record.lastScan = now.addingTimeInterval(-120)
        record.lastScanSeconds = 2.4
        record.previousScan = now.addingTimeInterval(-1020)
        record.devices = devices(now: now)
        return record
    }

    private static func devices(now: Date) -> [DeviceRecord] {
        let day: TimeInterval = 86400
        func device(
            _ last: UInt8, _ mac: String, _ vendor: String?, _ name: String?, _ kind: DeviceKind, _ evidence: KindEvidence?,
            ms: Double, ttl: Int = 64, ports: [UInt16] = [], services: [(String, String)] = [], known days: Double = 40,
            change: (inout DeviceRecord) -> Void = { _ in }
        ) -> DeviceRecord {
            let address = IPv4Address(192, 168, 1, last)
            var record = DeviceRecord(device: Device(address: address, firstSeen: now.addingTimeInterval(-days * day), lastSeen: now), at: now)
            record.mac = MACAddress(mac)
            record.id = record.mac?.description ?? DeviceRecord.temporaryID(address)
            record.vendorName = vendor
            record.hasPrivateAddress = vendor == nil
            record.hostname = name
            record.guessedKind = kind
            record.guessedBy = evidence
            record.responseMilliseconds = ms
            record.timeToLive = ttl
            record.openPorts = ports
            record.services = services.map { ServiceRecord(type: $0.0, name: $0.1) }
            record.firstSeen = now.addingTimeInterval(-days * day)
            record.lastSeen = now.addingTimeInterval(-120)
            change(&record)
            return record
        }
        return [
            device(1, "3C:37:86:10:9F:A2", "Netgear", "router.local", .router, .role, ms: 1.2, ports: [53, 80, 443]) {
                $0.isGateway = true
                $0.isFavorite = true
            },
            device(10, "00:11:32:5A:C4:19", "Synology", "attic-nas.local", .storage, .services, ms: 0.8, ports: [22, 80, 443, 445, 5000, 5001],
                   services: [("_smb._tcp", "attic-nas"), ("_http._tcp", "attic-nas"), ("_afpovertcp._tcp", "attic-nas")], known: 212) {
                $0.customName = "Attic NAS"
                $0.isFavorite = true
                $0.notifiesOffline = true
                $0.modelName = "DS224+"
            },
            device(12, "A4:83:E7:2C:51:07", "Apple", "studio-mac.local", .computer, .name, ms: 0.6, ports: [22, 445, 5000],
                   services: [("_ssh._tcp", "Studio Mac"), ("_smb._tcp", "Studio Mac")], known: 180),
            device(24, "F4:D4:88:6B:21:0E", "Apple", "macbook-pro.local", .computer, .role, ms: 0.1, known: 212) {
                $0.isThisMac = true
            },
            device(31, "D8:3A:DD:44:7B:C0", "Raspberry Pi", "pihole.local", .board, .manufacturer, ms: 1.9, ports: [22, 53, 80], known: 96),
            device(40, "48:A6:B8:91:3E:5D", "Sonos", "Sonos-Living-Room", .speaker, .description, ms: 3.4, ports: [1400], known: 150) {
                $0.makerName = "Sonos, Inc."
                $0.modelName = "Sonos One SL"
            },
            device(41, "8C:79:F5:0A:62:B3", "Samsung", "Samsung-TV.local", .television, .services, ms: 4.1, ports: [8001, 8002],
                   services: [("_airplay._tcp", "Living Room TV")], known: 150),
            device(52, "30:05:5C:7E:18:F4", "Brother", "BRW30055C7E18F4.local", .printer, .services, ms: 6.3, ports: [80, 515, 631, 9100],
                   services: [("_ipp._tcp", "Brother HL-L2350DW"), ("_printer._tcp", "Brother HL-L2350DW")], known: 120) {
                $0.customName = "Printer upstairs"
            },
            device(60, "EC:FA:BC:25:D9:11", "Espressif", "shelly-plug-kitchen", .smartHome, .name, ms: 12.8, ttl: 255, ports: [80], known: 60),
            device(61, "EC:FA:BC:25:E0:47", "Espressif", "shelly-plug-office", .smartHome, .name, ms: 14.2, ttl: 255, ports: [80], known: 60),
            device(73, "B2:4F:19:C3:6A:5E", nil, "iPhone-Kim.local", .phone, .name, ms: 18.5, known: 30),
            device(74, "9E:21:D7:40:8B:F6", nil, "Pixel-8.local", .phone, .name, ms: 22.0, known: 12),
            device(80, "5C:E9:1E:B7:03:9A", "Apple", "iPad.local", .tablet, .name, ms: 9.7, known: 75) {
                $0.isOnline = false
                $0.lastSeen = now.addingTimeInterval(-3 * 3600)
            },
            device(96, "D4:5D:64:8F:2A:C7", "ASUSTek", "gaming-pc", .computer, .system, ms: 2.2, ttl: 128, ports: [135, 139, 445, 3389], known: 140) {
                $0.isOnline = false
                $0.lastSeen = now.addingTimeInterval(-26 * 3600)
                $0.lastWake = now.addingTimeInterval(-5 * day)
            },
            device(117, "7A:C0:35:EE:14:D8", nil, nil, .phone, .privateAddress, ms: 31.6, known: 0) {
                $0.isNew = true
                $0.firstSeen = now.addingTimeInterval(-120)
            },
        ]
    }
}

/// Keeps nothing: the demo network must never end up between the real ones.
struct DemoStorage: NetworkStorage {
    func load(key: String) async -> NetworkRecord? { nil }
    func save(_ record: NetworkRecord) async {}
    func all() async -> [NetworkRecord] { [] }
    func removeAll() async {}
}
