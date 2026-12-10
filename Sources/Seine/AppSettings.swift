import Foundation
import Observation
import SeineKit

enum ScanInterval: Int, CaseIterable, Identifiable {
    case minute1 = 1
    case minutes5 = 5
    case minutes15 = 15
    case minutes30 = 30
    case hour1 = 60

    var id: Int { rawValue }
    var duration: Duration { .seconds(rawValue * 60) }
    var title: String {
        switch self {
        case .minute1: L("Every minute")
        case .minutes5: L("Every 5 minutes")
        case .minutes15: L("Every 15 minutes")
        case .minutes30: L("Every 30 minutes")
        case .hour1: L("Every hour")
        }
    }
}

enum AddressTimeout: Int, CaseIterable, Identifiable {
    case ms250 = 250
    case ms500 = 500
    case s1 = 1000
    case s2 = 2000

    var id: Int { rawValue }
    var duration: Duration { .milliseconds(rawValue) }
    var title: String {
        rawValue < 1000
            ? String(format: L("%@ ms"), Format.count(rawValue))
            : String(format: L("%@ s"), Format.count(rawValue / 1000))
    }
}

enum RequestLimit: Int, CaseIterable, Identifiable {
    case few = 16
    case some = 32
    case normal = 64
    case many = 128
    case most = 256

    var id: Int { rawValue }
    var title: String { Format.count(rawValue) }
}

/// Which addresses a scan covers.
enum ScanRange: Hashable {
    /// The network the Mac is on, as its netmask says.
    case automatic
    /// A range the user typed, such as `10.0.0.0/22`.
    case custom(Subnet)
}

/// Where the settings are kept: the user defaults in the app, memory in tests.
protocol SettingsStorage: AnyObject {
    func stored(_ key: String) -> Any?
    func store(_ value: Any?, _ key: String)
}

extension UserDefaults: SettingsStorage {
    func stored(_ key: String) -> Any? { object(forKey: key) }
    func store(_ value: Any?, _ key: String) { set(value, forKey: key) }
}

/// The choices in the Settings window.
@Observable
final class AppSettings {
    @ObservationIgnored private let storage: any SettingsStorage

    /// What a switch is before the user ever touched it. Every switch is listed, also the
    /// ones that start off, so a default never depends on what a missing value happens to
    /// read as.
    static let registeredDefaults: [String: Bool] = [
        "scansInBackground": true,
        "usesARP": true,
        "usesPing": true,
        "usesBonjour": true,
        "usesNetBIOS": false,
        "usesUPnP": true,
        "scansPorts": true,
        "notifiesNewDevice": true,
        "notifiesFavoriteOffline": true,
        "showsMenuBarItem": true,
    ]

    var scansInBackground: Bool { didSet { storage.store(scansInBackground, "scansInBackground") } }
    var scanInterval: ScanInterval { didSet { storage.store(scanInterval.rawValue, "scanInterval") } }
    /// The keys of the networks the background scan may run on. Empty: on every network that
    /// was scanned by hand before.
    var backgroundNetworks: Set<String> { didSet { storage.store(backgroundNetworks.sorted(), "backgroundNetworks") } }
    /// Nil is automatic. Otherwise the typed range.
    var customRange: Subnet? { didSet { storage.store(customRange?.description, "customRange") } }
    var usesARP: Bool { didSet { storage.store(usesARP, "usesARP") } }
    var usesPing: Bool { didSet { storage.store(usesPing, "usesPing") } }
    var usesBonjour: Bool { didSet { storage.store(usesBonjour, "usesBonjour") } }
    var usesNetBIOS: Bool { didSet { storage.store(usesNetBIOS, "usesNetBIOS") } }
    var usesUPnP: Bool { didSet { storage.store(usesUPnP, "usesUPnP") } }
    var scansPorts: Bool { didSet { storage.store(scansPorts, "scansPorts") } }
    var addressTimeout: AddressTimeout { didSet { storage.store(addressTimeout.rawValue, "addressTimeout") } }
    var requestLimit: RequestLimit { didSet { storage.store(requestLimit.rawValue, "requestLimit") } }
    var notifiesNewDevice: Bool { didSet { storage.store(notifiesNewDevice, "notifiesNewDevice") } }
    var notifiesFavoriteOffline: Bool { didSet { storage.store(notifiesFavoriteOffline, "notifiesFavoriteOffline") } }
    var showsMenuBarItem: Bool { didSet { storage.store(showsMenuBarItem, "showsMenuBarItem") } }

    init(storage: any SettingsStorage = UserDefaults.standard) {
        self.storage = storage
        func flag(_ key: String) -> Bool {
            storage.stored(key) as? Bool ?? Self.registeredDefaults[key] ?? false
        }
        scansInBackground = flag("scansInBackground")
        scanInterval = (storage.stored("scanInterval") as? Int).flatMap(ScanInterval.init(rawValue:)) ?? .minutes5
        backgroundNetworks = Set(storage.stored("backgroundNetworks") as? [String] ?? [])
        customRange = (storage.stored("customRange") as? String).flatMap { Subnet($0) }
        usesARP = flag("usesARP")
        usesPing = flag("usesPing")
        usesBonjour = flag("usesBonjour")
        usesNetBIOS = flag("usesNetBIOS")
        usesUPnP = flag("usesUPnP")
        scansPorts = flag("scansPorts")
        addressTimeout = (storage.stored("addressTimeout") as? Int).flatMap(AddressTimeout.init(rawValue:)) ?? .ms500
        requestLimit = (storage.stored("requestLimit") as? Int).flatMap(RequestLimit.init(rawValue:)) ?? .normal
        notifiesNewDevice = flag("notifiesNewDevice")
        notifiesFavoriteOffline = flag("notifiesFavoriteOffline")
        showsMenuBarItem = flag("showsMenuBarItem")
    }
}
