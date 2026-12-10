import Foundation
import SeineKit

/// A service a device announces, as it is kept between scans.
nonisolated struct ServiceRecord: Hashable, Codable {
    var type: String
    var name: String
}

/// A device as the app knows it: what the scans found, plus what the user said about it
/// (a name, a favourite, seen before). Kept on disk per network, so a device that is switched
/// off stays in the list.
nonisolated struct DeviceRecord: Identifiable, Hashable, Codable {
    /// The MAC address when it is known, since that stays when the address changes. Otherwise
    /// `ip:` and the address.
    var id: String
    var address: IPv4Address
    var mac: MACAddress?
    var vendorName: String?
    /// The device uses a private (randomised) MAC address, so it has no manufacturer.
    var hasPrivateAddress = false
    var hostname: String?
    /// The name the user gave it. Wins over every found name.
    var customName: String?
    var services: [ServiceRecord] = []
    var openPorts: [UInt16] = []
    var responseMilliseconds: Double?
    /// The time to live its ping reply arrived with: a hint at the system it runs.
    var timeToLive: Int?
    /// What the device says about itself over UPnP.
    var announcedName: String?
    var makerName: String?
    var modelName: String?
    var announcedType: String?
    var isGateway = false
    var isThisMac = false
    var firstSeen: Date
    var lastSeen: Date
    var isOnline = true
    /// Found in a scan after the first one of this network, and not marked as known yet.
    var isNew = false
    var isFavorite = false
    /// What the user wants to hear about this one device.
    var notifiesOffline = false
    var notifiesOnline = false
    var notifiesAddressChange = false
    /// The last time a Wake-on-LAN packet brought it online.
    var lastWake: Date?
    /// The kind the user picked. Nil follows the guess.
    var chosenKind: DeviceKind?
    var guessedKind: DeviceKind = .unknown
    /// What the guess rests on. Nil for an unknown kind.
    var guessedBy: KindEvidence?
    /// Still being found out during a scan: the name and manufacturer can follow.
    var isBeingIdentified = false
    /// Set on the grey rows that stand in for devices a running scan has yet to find. Never
    /// stored.
    var placeholderIndex: Int?

    static func temporaryID(_ address: IPv4Address) -> String {
        "ip:\(address)"
    }

    var kind: DeviceKind { chosenKind ?? guessedKind }

    /// What the device is called in lists.
    var displayName: String {
        if let customName, !customName.isEmpty { return customName }
        if let found = foundName { return found }
        if isGateway { return L("Router") }
        if isThisMac { return L("This Mac") }
        return L("Unknown device")
    }

    /// The name the device itself gave, tidied: without the local domain.
    var foundName: String? {
        if let hostname, !hostname.isEmpty {
            for suffix in [".local.", ".local", "."] where hostname.hasSuffix(suffix) && hostname.count > suffix.count {
                return String(hostname.dropLast(suffix.count))
            }
            return hostname
        }
        return services.first { !$0.name.isEmpty }?.name ?? announcedName
    }

    var hasName: Bool {
        !(customName ?? "").isEmpty || foundName != nil
    }

    var vendorTitle: String {
        if let name = vendorName ?? makerName { return name }
        return hasPrivateAddress ? L("Private address") : L("Unknown")
    }

    var responseTime: String {
        guard isOnline, let responseMilliseconds else { return "-" }
        return Format.responseTime(milliseconds: responseMilliseconds)
    }

    /// The columns a list can be sorted on need a value for every row.
    var macSortKey: String { mac?.description ?? "~" }
    var vendorSortKey: String { vendorName?.lowercased() ?? "~" }
    var responseSortKey: Double { isOnline ? responseMilliseconds ?? .greatestFiniteMagnitude : .greatestFiniteMagnitude }
    var nameSortKey: String { hasName ? displayName.lowercased() : "~" }

    static func placeholder(_ index: Int) -> DeviceRecord {
        var record = DeviceRecord(device: Device(address: IPv4Address(rawValue: 0), firstSeen: .distantPast, lastSeen: .distantPast), at: .distantPast)
        record.id = "placeholder:\(index)"
        record.placeholderIndex = index
        return record
    }

    /// Takes over what a scan learned. What the user set is left alone.
    mutating func update(from device: Device, at now: Date) {
        address = device.address
        if let mac = device.mac { self.mac = mac }
        switch device.vendor {
        case let .named(name):
            vendorName = name
            hasPrivateAddress = false
        case .privateAddress:
            vendorName = nil
            hasPrivateAddress = true
        case nil:
            break
        }
        if let hostname = device.hostname { self.hostname = hostname }
        if !device.services.isEmpty {
            services = device.services.map { ServiceRecord(type: $0.type, name: $0.name) }
        }
        if !device.openPorts.isEmpty { openPorts = device.openPorts.map(\.port) }
        if let time = device.roundTripTime { responseMilliseconds = Format.milliseconds(time) }
        if let hops = device.timeToLive { timeToLive = hops }
        if let description = device.description {
            announcedName = description.friendlyName
            makerName = description.manufacturer
            modelName = description.modelName
            announcedType = description.deviceType
        }
        isGateway = device.isGateway
        isThisMac = device.isThisMac
        lastSeen = now
        isOnline = true
        let guess = DeviceKind.guessWithEvidence(
            hostname: hostname,
            serviceTypes: services.map(\.type),
            serviceNames: services.map(\.name),
            vendor: vendorName.map(Vendor.named) ?? (hasPrivateAddress ? .privateAddress : nil),
            openPorts: openPorts,
            isGateway: isGateway,
            isThisMac: isThisMac,
            description: UPnPDescription(friendlyName: announcedName, manufacturer: makerName, modelName: modelName, deviceType: announcedType),
            timeToLive: timeToLive
        )
        guessedKind = guess.kind
        guessedBy = guess.evidence
    }

    init(device: Device, at now: Date) {
        id = device.mac.map(\.description) ?? Self.temporaryID(device.address)
        address = device.address
        firstSeen = now
        lastSeen = now
        update(from: device, at: now)
    }

    /// Whether the device matches what was typed in the search field.
    func matches(_ query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return true }
        let fields = [displayName, hostname ?? "", address.description, mac?.description ?? "", vendorName ?? makerName ?? "", modelName ?? ""]
        if fields.contains(where: { $0.localizedCaseInsensitiveContains(needle) }) { return true }
        // A MAC address typed with dashes or without separators.
        let plain = needle.filter(\.isHexDigit).lowercased()
        guard plain.count >= 4, let mac else { return false }
        return mac.description.filter(\.isHexDigit).lowercased().contains(plain)
    }
}

nonisolated extension IPv4Address: Codable {
    public init(from decoder: any Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(UInt32.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

nonisolated extension MACAddress: Codable {
    public init(from decoder: any Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let address = MACAddress(text) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not a MAC address: \(text)"))
        }
        self = address
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}

/// Everything kept about one network between launches.
nonisolated struct NetworkRecord: Codable, Hashable {
    /// The gateway's MAC address when it is known, else the subnet: what tells one home
    /// network from another that uses the same addresses.
    var key: String
    var name: String
    var subnet: String
    var lastScan: Date?
    var lastScanSeconds: Double?
    /// The scan before the last one, for "new since".
    var previousScan: Date?
    var devices: [DeviceRecord] = []
}

/// Where the networks are kept: one JSON file per network in Application Support. A protocol,
/// so tests keep them in memory.
nonisolated protocol NetworkStorage: Sendable {
    func load(key: String) async -> NetworkRecord?
    func save(_ record: NetworkRecord) async
    func all() async -> [NetworkRecord]
    func removeAll() async
}

actor NetworkFiles: NetworkStorage {
    private let folder: URL

    init(folder: URL? = nil) {
        self.folder = folder ?? URL.applicationSupportDirectory.appending(path: "Seine/Networks", directoryHint: .isDirectory)
    }

    private func url(_ key: String) -> URL {
        let safe = key.map { $0.isLetter || $0.isNumber ? $0 : "-" }
        return folder.appending(path: String(safe) + ".json")
    }

    func load(key: String) -> NetworkRecord? {
        guard let data = try? Data(contentsOf: url(key)) else { return nil }
        return try? Self.decoder.decode(NetworkRecord.self, from: data)
    }

    func save(_ record: NetworkRecord) {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Self.encoder.encode(record).write(to: url(record.key), options: .atomic)
        } catch {
            NSLog("Seine: could not save network %@: %@", record.key, String(describing: error))
        }
    }

    func all() -> [NetworkRecord] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { file in
            (try? Data(contentsOf: file)).flatMap { try? Self.decoder.decode(NetworkRecord.self, from: $0) }
        }
    }

    func removeAll() {
        try? FileManager.default.removeItem(at: folder)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

extension DeviceRecord {
    var tone: Tone {
        if !isOnline { return .neutral }
        return isNew ? .attention : .accent
    }
}
