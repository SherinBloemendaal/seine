import Foundation
import SeineKit
import Testing
@testable import Seine

/// Keeps the networks in memory, so a test leaves nothing on disk.
actor MemoryNetworks: NetworkStorage {
    private var records: [String: NetworkRecord] = [:]

    func load(key: String) -> NetworkRecord? { records[key] }
    func save(_ record: NetworkRecord) { records[record.key] = record }
    func all() -> [NetworkRecord] { Array(records.values) }
    func removeAll() { records = [:] }
}

final class MemorySettings: SettingsStorage {
    var values: [String: Any] = [:]

    func stored(_ key: String) -> Any? { values[key] }
    func store(_ value: Any?, _ key: String) { values[key] = value }
}

private let subnet = Subnet("192.168.1.0/24")!
nonisolated private let start = Date(timeIntervalSince1970: 1_800_000_000)

private func mac(_ last: UInt8) -> MACAddress {
    MACAddress(String(format: "00:11:32:B7:5E:%02X", last))!
}

private func device(_ host: UInt8, mac address: MACAddress? = nil, name: String? = nil, gateway: Bool = false, at date: Date = start) -> Device {
    Device(
        address: IPv4Address(192, 168, 1, host),
        mac: address,
        hostname: name,
        roundTripTime: .milliseconds(4),
        isGateway: gateway,
        firstSeen: date,
        lastSeen: date
    )
}

private func events(_ devices: [Device]) -> AsyncStream<ScanEvent> {
    AsyncStream { continuation in
        continuation.yield(.started(totalHosts: 254))
        for device in devices { continuation.yield(.deviceFound(device)) }
        continuation.yield(.progress(done: 254, total: 254))
        continuation.yield(.finished(ScanSummary(subnet: subnet, hostsScanned: 254, devicesFound: devices.count, duration: .seconds(6), usedPing: true, usedARP: true)))
        continuation.finish()
    }
}

/// A clock a test moves by hand.
nonisolated final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = start

    var now: Date {
        lock.lock()
        defer { lock.unlock() }
        return date
    }

    func advance(_ seconds: TimeInterval) {
        lock.lock()
        date += seconds
        lock.unlock()
    }
}

private func makeModel(clock: TestClock = TestClock(), settings: MemorySettings = MemorySettings()) -> AppModel {
    let model = AppModel(settings: AppSettings(storage: settings), storage: MemoryNetworks(), now: { clock.now })
    model.adopt(NetworkRecord(key: subnet.description, name: "Home", subnet: subnet.description))
    return model
}

@Suite("Scan results in the model")
struct AppModelScanTests {
    @Test("The first scan lists the devices and marks none of them new")
    func firstScan() async {
        let model = makeModel()
        var outcome: ScanOutcome?
        model.scanFinished = { outcome = $0 }

        await model.run(events([device(1, mac: mac(1), name: "router", gateway: true), device(60, mac: mac(60), name: "nas.local")]), background: false).value

        #expect(model.devices.count == 2)
        #expect(model.count(.online) == 2)
        #expect(model.count(.new) == 0)
        #expect(model.hasScanned)
        #expect(!model.isScanning)
        #expect(outcome?.newDevices.isEmpty == true)
        // The gateway's MAC address names the network from then on.
        #expect(model.network?.key == mac(1).description)
        #expect(model.devices.first { $0.address == IPv4Address(192, 168, 1, 60) }?.displayName == "nas")
    }

    @Test("A device that appears in a later scan is new, and one that stays away goes offline")
    func laterScan() async {
        let clock = TestClock()
        let model = makeModel(clock: clock)
        await model.run(events([device(1, mac: mac(1), gateway: true), device(60, mac: mac(60))]), background: false).value

        clock.advance(600)
        var outcome: ScanOutcome?
        model.scanFinished = { outcome = $0 }
        await model.run(events([device(1, mac: mac(1), gateway: true), device(88, mac: mac(88), name: "echo")]), background: true).value

        #expect(model.devices.count == 3)
        #expect(model.count(.online) == 2)
        #expect(model.count(.offline) == 1)
        #expect(model.newDevices.map(\.id) == [mac(88).description])
        #expect(outcome?.newDevices.map(\.id) == [mac(88).description])
        #expect(outcome?.wasBackground == true)
        // Nobody asked to hear about the device that went offline.
        #expect(outcome?.wentOffline.isEmpty == true)

        model.markAllKnown()
        #expect(model.count(.new) == 0)
    }

    @Test("Offline, online and address changes are reported only for devices that ask for it")
    func perDeviceNotifications() async {
        let clock = TestClock()
        let settings = MemorySettings()
        settings.values["notifiesFavoriteOffline"] = false
        let model = makeModel(clock: clock, settings: settings)
        await model.run(events([device(1, mac: mac(1), gateway: true), device(60, mac: mac(60)), device(77, mac: mac(77))]), background: false).value
        model.update(mac(60).description) { $0.notifiesOffline = true }
        model.update(mac(77).description) {
            $0.notifiesOnline = true
            $0.notifiesAddressChange = true
        }

        clock.advance(600)
        var outcome: ScanOutcome?
        model.scanFinished = { outcome = $0 }
        await model.run(events([device(1, mac: mac(1), gateway: true)]), background: true).value
        #expect(outcome?.wentOffline.map(\.id) == [mac(60).description])
        #expect(outcome?.cameOnline.isEmpty == true)

        clock.advance(600)
        await model.run(events([device(1, mac: mac(1), gateway: true), device(91, mac: mac(77))]), background: true).value
        #expect(outcome?.cameOnline.map(\.id) == [mac(77).description])
        #expect(outcome?.addressChanged.map(\.previous) == [IPv4Address(192, 168, 1, 77)])
        #expect(outcome?.addressChanged.first?.device.address == IPv4Address(192, 168, 1, 91))
        #expect(outcome?.wentOffline.isEmpty == true)
    }

    @Test("A favourite that goes offline is reported while the setting is on")
    func favouriteOffline() async {
        let clock = TestClock()
        let settings = MemorySettings()
        settings.values["notifiesFavoriteOffline"] = true
        let model = makeModel(clock: clock, settings: settings)
        await model.run(events([device(1, mac: mac(1), gateway: true), device(60, mac: mac(60))]), background: false).value
        model.update(mac(60).description) { $0.isFavorite = true }

        clock.advance(600)
        var outcome: ScanOutcome?
        model.scanFinished = { outcome = $0 }
        await model.run(events([device(1, mac: mac(1), gateway: true)]), background: true).value

        #expect(outcome?.wentOffline.map(\.id) == [mac(60).description])
        #expect(model.favorites.first?.isOnline == false)
    }

    @Test("An address that answers before its MAC address is known stays one device")
    func addressThenMAC() async {
        let model = makeModel()
        let stream = AsyncStream<ScanEvent> { continuation in
            continuation.yield(.deviceFound(device(60)))
            continuation.yield(.deviceUpdated(device(60, mac: mac(60), name: "nas")))
            continuation.yield(.finished(ScanSummary(subnet: subnet, hostsScanned: 254, devicesFound: 1, duration: .seconds(1), usedPing: true, usedARP: true)))
            continuation.finish()
        }
        await model.run(stream, background: false).value

        #expect(model.devices.count == 1)
        #expect(model.devices.first?.id == mac(60).description)
        #expect(model.devices.first?.displayName == "nas")
    }

    @Test("What the user set survives the next scan")
    func userChoicesSurvive() async {
        let clock = TestClock()
        let model = makeModel(clock: clock)
        await model.run(events([device(60, mac: mac(60), name: "ds220")]), background: false).value
        model.update(mac(60).description) {
            $0.customName = "Backups"
            $0.chosenKind = .storage
            $0.isFavorite = true
        }

        clock.advance(600)
        await model.run(events([device(60, mac: mac(60), name: "ds220")]), background: false).value

        let record = model.devices.first
        #expect(record?.displayName == "Backups")
        #expect(record?.kind == .storage)
        #expect(record?.isFavorite == true)
        #expect(record?.firstSeen == start)
    }

    @Test("A range that is too large is explained, and the scan ends")
    func tooManyHosts() async {
        let model = makeModel()
        let stream = AsyncStream<ScanEvent> { continuation in
            continuation.yield(.failed(.tooManyHosts(count: 1_000_000, limit: 65_534)))
            continuation.finish()
        }
        await model.run(stream, background: false).value

        #expect(!model.isScanning)
        #expect(model.scanFailure != nil)
    }

    @Test("The search finds a device by name, address and MAC address in any notation")
    func search() async {
        let model = makeModel()
        await model.run(events([device(1, mac: mac(1), name: "fritz.box", gateway: true), device(60, mac: mac(60), name: "nas.local")]), background: false).value

        for query in ["nas", "1.60", "00-11-32-b7-5e-3c", "0011.32b7.5e3c", " NAS "] {
            model.search = query
            #expect(model.visibleDevices.map(\.address) == [IPv4Address(192, 168, 1, 60)], "query \(query)")
        }
        model.search = "printer"
        #expect(model.visibleDevices.isEmpty)
    }

    @Test("Opening a device that the filter hides shows it in the full list")
    func openHiddenDevice() async {
        let model = makeModel()
        await model.run(events([device(1, mac: mac(1), gateway: true), device(60, mac: mac(60))]), background: false).value
        model.screen = .networkInfo
        model.search = "nothing"

        model.open(model.devices[1], tab: .ports)

        #expect(model.screen == .devices(.all))
        #expect(model.search.isEmpty)
        #expect(model.openedDeviceID == model.devices[1].id)
        #expect(model.inspectorTab == .ports)

        model.forget(model.devices[1].id)
        #expect(model.openedDeviceID == nil)
        #expect(model.devices.count == 1)
    }

    @Test("The export has a header and one quoted line per device")
    func export() async {
        let model = makeModel()
        await model.run(events([device(60, mac: mac(60), name: "nas")]), background: false).value
        model.update(mac(60).description) { $0.customName = "Backups, \"old\"" }

        let lines = model.exportCSV(model.devices).split(separator: "\n")

        #expect(lines.count == 2)
        #expect(lines[1].contains("\"Backups, \"\"old\"\"\""))
        #expect(lines[1].contains("192.168.1.60"))
        #expect(lines[1].contains(mac(60).description))
    }
}

@Suite("Stored records and settings")
struct StorageTests {
    @Test("A network survives being written to disk and read back")
    func roundTrip() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "seine-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = NetworkFiles(folder: folder)
        var record = NetworkRecord(key: "00:11:32:B7:5E:01", name: "Home", subnet: "192.168.1.0/24")
        var stored = DeviceRecord(device: device(60, mac: mac(60), name: "nas"), at: start)
        stored.customName = "Backups"
        stored.notifiesOffline = true
        stored.lastWake = start
        stored.openPorts = [22, 5000]
        record.devices = [stored]
        record.lastScan = start

        await files.save(record)

        #expect(await files.load(key: record.key) == record)
        #expect(await files.all() == [record])
        await files.removeAll()
        #expect(await files.all().isEmpty)
    }

    @Test("Settings keep their values and start with the documented defaults")
    func settings() {
        let storage = MemorySettings()
        let fresh = AppSettings(storage: storage)
        #expect(fresh.usesARP && fresh.usesPing && fresh.usesBonjour)
        #expect(!fresh.usesNetBIOS)
        #expect(fresh.scanInterval == .minutes5)

        fresh.usesNetBIOS = true
        fresh.scanInterval = ScanInterval.allCases.last!
        fresh.customRange = Subnet("10.0.0.0/23")
        fresh.backgroundNetworks = ["a", "b"]

        let again = AppSettings(storage: storage)
        #expect(again.usesNetBIOS)
        #expect(again.scanInterval == ScanInterval.allCases.last!)
        #expect(again.customRange == Subnet("10.0.0.0/23"))
        #expect(again.backgroundNetworks == ["a", "b"])
    }
}

@Suite("Texts and guesses")
struct TextTests {
    @Test("A device is named after what the user typed, then what it calls itself")
    func names() {
        var record = DeviceRecord(device: device(60, name: "ds220.local."), at: start)
        #expect(record.displayName == "ds220")
        record.customName = "Backups"
        #expect(record.displayName == "Backups")
        record.customName = ""
        #expect(record.displayName == "ds220")
        #expect(DeviceRecord(device: device(1, gateway: true), at: start).hasName == false)
    }

    @Test("Open ports say what a device probably is, and where its web page lives")
    func portHints() {
        let address = IPv4Address(192, 168, 1, 137)
        #expect(PortHint.guess([80, 443, 554, 8080]) != nil)
        #expect(PortHint.guess([22]) == nil)
        #expect(PortHint.webURL(address, ports: [80, 443])?.absoluteString == "http://192.168.1.137")
        #expect(PortHint.webURL(address, ports: [443])?.absoluteString == "https://192.168.1.137")
        #expect(PortHint.webURL(address, ports: [5001])?.absoluteString == "https://192.168.1.137:5001")
        #expect(PortHint.webURL(address, ports: [22, 445]) == nil)
    }

    @Test("A ping log line is a reply or a timeout")
    func pingLog() {
        let reply = PingLog.line(PingSample(sequence: 23, milliseconds: 2.1, ttl: 64, bytes: 64), address: "192.168.1.60")
        #expect(reply.contains("192.168.1.60") && reply.contains("23") && reply.contains("64"))
        #expect(PingLog.line(PingSample(sequence: 5), address: "192.168.1.77").contains("icmp_seq=5"))
    }

    @Test("Every text the app shows has a Dutch translation with the same placeholders")
    func catalog() throws {
        let sources = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "Sources/Seine")
        let catalog = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: sources.appending(path: "Resources/Localizable.xcstrings"))) as? [String: Any])
        let strings = try #require(catalog["strings"] as? [String: [String: Any]])
        for (key, entry) in strings {
            let localizations = entry["localizations"] as? [String: [String: [String: String]]]
            let dutch = localizations?["nl"]?["stringUnit"]?["value"]
            #expect(dutch != nil, "no Dutch for \(key)")
            guard let dutch else { continue }
            #expect(dutch.components(separatedBy: "%@").count == key.components(separatedBy: "%@").count, "placeholders differ for \(key)")
            #expect(!dutch.contains("\u{2014}") && !dutch.contains("\u{2013}"), "dash in \(key)")
        }

        // Every text in the code is in the catalog, so none shows up in English only.
        let pattern = /\bL\("((?:[^"\\]|\\.)*)"\)/
        var used: Set<String> = []
        for file in try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil) where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            for match in text.matches(of: pattern) {
                used.insert(String(match.1).replacingOccurrences(of: "\\\"", with: "\""))
            }
        }
        #expect(used.count > 300)
        let missing = used.subtracting(strings.keys).sorted()
        #expect(missing.isEmpty, "not in the catalog: \(missing)")
    }
}
