/// What sort of thing a device most likely is. A guess from what the device shows of itself:
/// the services it announces, its name, its manufacturer and the ports it has open.
public enum DeviceKind: String, Hashable, Sendable, CaseIterable, Codable {
    case router
    case computer
    case phone
    case tablet
    case television
    case speaker
    case smartHome
    case storage
    case printer
    /// A single-board computer or a bare module, such as a Raspberry Pi.
    case board
    case unknown

    /// The group the kind is listed under.
    public var category: DeviceCategory {
        switch self {
        case .computer, .board: .computers
        case .phone, .tablet: .phonesAndTablets
        case .television, .speaker: .mediaAndAudio
        case .smartHome: .smartHome
        case .router, .storage: .networkAndStorage
        case .printer: .printers
        case .unknown: .unknown
        }
    }
}

/// The groups a device list is split into.
public enum DeviceCategory: String, Hashable, Sendable, CaseIterable, Codable {
    case computers
    case phonesAndTablets
    case mediaAndAudio
    case smartHome
    case networkAndStorage
    case printers
    case unknown
}

/// What a guess of the kind rests on, strongest first.
public enum KindEvidence: String, Hashable, Sendable, Codable {
    /// Its place in the network: the router, or this Mac.
    case role
    /// Its name, or the name of a service it announces.
    case name
    /// The services it announces.
    case services
    /// What it says about itself over UPnP.
    case description
    case manufacturer
    case openPorts
    /// How its system answers a ping.
    case system
    /// Nothing but a private MAC address: the weakest ground there is.
    case privateAddress
}

public extension Device {
    /// The most likely kind of this device. The strongest evidence wins: what the device says
    /// it is (its services), then its name, then who built it, then its open ports.
    var kind: DeviceKind {
        DeviceKind.guess(
            hostname: hostname,
            serviceTypes: services.map(\.type),
            serviceNames: services.map(\.name),
            vendor: vendor,
            openPorts: openPorts.map(\.port),
            isGateway: isGateway,
            isThisMac: isThisMac,
            description: description,
            timeToLive: timeToLive
        )
    }
}

public extension DeviceKind {
    /// The guess from the separate facts, so stored devices can be classified too.
    static func guess(
        hostname: String?,
        serviceTypes: [String],
        serviceNames: [String] = [],
        vendor: Vendor?,
        openPorts: [UInt16],
        isGateway: Bool,
        isThisMac: Bool,
        description: UPnPDescription? = nil,
        timeToLive: Int? = nil
    ) -> DeviceKind {
        guessWithEvidence(
            hostname: hostname,
            serviceTypes: serviceTypes,
            serviceNames: serviceNames,
            vendor: vendor,
            openPorts: openPorts,
            isGateway: isGateway,
            isThisMac: isThisMac,
            description: description,
            timeToLive: timeToLive
        ).kind
    }

    /// The guess, and what it rests on. No evidence for an unknown kind.
    static func guessWithEvidence(
        hostname: String?,
        serviceTypes: [String],
        serviceNames: [String] = [],
        vendor: Vendor?,
        openPorts: [UInt16],
        isGateway: Bool,
        isThisMac: Bool,
        description: UPnPDescription? = nil,
        timeToLive: Int? = nil
    ) -> (kind: DeviceKind, evidence: KindEvidence?) {
        if isThisMac { return (.computer, .role) }
        if isGateway { return (.router, .role) }

        let types = Set(serviceTypes.map { $0.lowercased() })
        let names = ([hostname] + serviceNames.map(Optional.some)).compactMap { $0?.lowercased() }.filter { !$0.isEmpty }
        // The maker a device names itself stands in when its address tells none.
        var vendorName = ""
        var evidenceOfVendor = KindEvidence.manufacturer
        if case let .named(name) = vendor {
            vendorName = name.lowercased()
        } else if let maker = description?.manufacturer {
            vendorName = maker.lowercased()
            evidenceOfVendor = .description
        }

        if let kind = fromNames(names) { return (kind, .name) }
        if let kind = fromServices(types, vendorName: vendorName) { return (kind, .services) }
        if let description, let kind = fromDescription(description) { return (kind, .description) }
        if let kind = fromVendor(vendorName) { return (kind, evidenceOfVendor) }
        if let kind = fromPorts(Set(openPorts), vendorName: vendorName) { return (kind, .openPorts) }
        // Windows starts its packets at 128 hops; Apple, Android and Linux at 64.
        let startsAt128 = timeToLive.map { initialTimeToLive($0) == 128 } ?? false
        if startsAt128 { return (.computer, .system) }
        // A private address and nothing else to show: phones do that, and little else does.
        if vendor == .privateAddress { return (.phone, .privateAddress) }
        return (.unknown, nil)
    }

    /// The value a packet most likely started with, from what was left of it on arrival:
    /// systems start at 64, 128 or 255, and every router on the way takes one off.
    static func initialTimeToLive(_ received: Int) -> Int {
        received <= 64 ? 64 : received <= 128 ? 128 : 255
    }

    /// What a device calls itself over UPnP: its own words for its name and model first, then
    /// the type it registered as.
    private static func fromDescription(_ description: UPnPDescription) -> DeviceKind? {
        let names = [description.friendlyName, description.modelName].compactMap { $0?.lowercased() }
        if let kind = fromNames(names) { return kind }
        guard let type = description.deviceType?.lowercased() else { return nil }
        let rules: [(DeviceKind, [String])] = [
            (.router, ["internetgatewaydevice", "wlanaccesspoint", "wfadevice", "wandevice"]),
            (.speaker, ["zoneplayer", "speaker"]),
            (.printer, ["printer", "scanner"]),
            (.storage, ["mediaserver"]),
            (.television, ["mediarenderer", "tvdevice", "dial", "screen"]),
            (.smartHome, ["light", "hvac", "securitycamera", "sensor", "bridge", "controllee"]),
        ]
        return rules.first { rule in rule.1.contains { type.contains($0) } }?.0
    }

    private static func contains(_ texts: [String], any words: [String]) -> Bool {
        texts.contains { text in words.contains { mentions(text, $0) } }
    }

    /// Whether a lower case text mentions a word of a rule.
    ///
    /// A long word, or one with a dash or space in it, may stand anywhere in the text. A short
    /// plain one (up to four letters or digits) has to start a part of the text, where parts
    /// are what dashes, dots, spaces and the like separate. Otherwise "nas" would find a NAS
    /// in "macbook-van-jonas", "nest" a thermostat in "ernests-imac" and "ring" a doorbell in
    /// "Murata Manufacturing".
    static func mentions(_ text: String, _ word: String) -> Bool {
        guard word.count <= 4, word.allSatisfy({ $0.isLetter || $0.isNumber }) else { return text.contains(word) }
        return text.split(whereSeparator: { !($0.isLetter || $0.isNumber) }).contains { $0.hasPrefix(word) }
    }

    /// A name the owner or the maker gave says most: "iPhone van Lotte" is a phone whatever
    /// else it announces.
    private static func fromNames(_ names: [String]) -> DeviceKind? {
        guard !names.isEmpty else { return nil }
        let rules: [(DeviceKind, [String])] = [
            (.phone, ["iphone", "android", "galaxy-s", "galaxy s", "pixel-", "pixel ", "oneplus", "huawei-p", "redmi", "phone"]),
            (.tablet, ["ipad", "galaxy-tab", "galaxy tab", "tablet", "kindle", "surface-go"]),
            (.television, ["appletv", "apple-tv", "apple tv", "chromecast", "bravia", "smart-tv", "smart tv", "smarttv", "firetv", "fire-tv", "roku", "shield", "webos", "tizen", "-tv", " tv"]),
            (.speaker, ["homepod", "sonos", "echo", "nest-audio", "nest-mini", "google-home", "soundbar", "speaker", "denon", "marantz", "heos", "bose"]),
            (.printer, ["printer", "laserjet", "officejet", "deskjet", "envy", "hl-l", "mfc-", "dcp-", "epson", "canon", "pixma", "ecotank", "brother", "lexmark", "kyocera", "xerox"]),
            (.storage, ["diskstation", "synology", "qnap", "nas", "ds2", "ds4", "ds7", "ds9", "mycloud", "readynas", "truenas", "unraid"]),
            (.router, ["router", "fritz", "gateway", "unifi", "airport", "accesspoint", "access-point", "openwrt", "orbi", "deco", "eero", "switch", "mikrotik", "edgerouter", "modem", "repeater"]),
            (.smartHome, ["hue", "nest", "thermostat", "tado", "shelly", "tasmota", "esphome", "homewizard", "roborock", "roomba", "doorbell", "ring-", "camera", "cam-", "plug", "tuya", "homeassistant", "home-assistant", "homebridge", "p1-meter", "wled", "ikea", "tradfri", "dirigera"]),
            (.board, ["raspberrypi", "raspberry", "rpi", "pi-hole", "pihole", "octopi", "arduino", "esp32", "esp8266", "esp-"]),
            (.computer, ["macbook", "imac", "mac-mini", "macmini", "mac-studio", "macstudio", "mac-pro", "macpro", "desktop-", "laptop", "thinkpad", "-pc", "pc-", "workstation", "ubuntu", "debian", "windows", "surface"]),
        ]
        return rules.first { contains(names, any: $0.1) }?.0
    }

    private static func fromServices(_ types: Set<String>, vendorName: String) -> DeviceKind? {
        func has(_ wanted: String...) -> Bool {
            wanted.contains { types.contains($0) }
        }
        if has("_ipp._tcp", "_ipps._tcp", "_printer._tcp", "_pdl-datastream._tcp", "_scanner._tcp", "_uscan._tcp") {
            return .printer
        }
        // A Sonos is a speaker also when it takes AirPlay, as the newer ones do.
        if has("_sonos._tcp") { return .speaker }
        if has("_spotify-connect._tcp") && !has("_airplay._tcp") { return .speaker }
        if has("_googlecast._tcp", "_androidtvremote2._tcp", "_amzn-wplay._tcp", "_roku._tcp", "_mediaremotetv._tcp") {
            return .television
        }
        if has("_hap._tcp", "_hap._udp", "_hue._tcp", "_matter._tcp", "_matterc._udp", "_homekit._tcp", "_miio._udp", "_shelly._tcp", "_esphomelib._tcp", "_home-assistant._tcp", "_homebridge._tcp") {
            return .smartHome
        }
        if has("_adisk._tcp", "_nfs._tcp") || (has("_smb._tcp", "_afpovertcp._tcp") && has("_http._tcp") && !has("_ssh._tcp", "_companion-link._tcp")) {
            return .storage
        }
        if has("_raop._tcp") && !has("_airplay._tcp") { return .speaker }
        if has("_airplay._tcp") && !has("_companion-link._tcp", "_ssh._tcp", "_smb._tcp") { return .television }
        if has("_apple-mobdev2._tcp", "_apple-mobdev._tcp") { return .phone }
        if has("_ssh._tcp", "_sftp-ssh._tcp", "_smb._tcp", "_afpovertcp._tcp", "_rfb._tcp", "_workstation._tcp", "_device-info._tcp") {
            return .computer
        }
        return nil
    }

    private static func fromVendor(_ vendor: String) -> DeviceKind? {
        guard !vendor.isEmpty else { return nil }
        let rules: [(DeviceKind, [String])] = [
            (.router, ["avm", "ubiquiti", "tp-link", "netgear", "cisco", "mikrotik", "zyxel", "d-link", "aruba", "juniper", "linksys", "asustek", "draytek", "sagemcom", "arcadyan", "technicolor", "eero", "ruckus", "huawei tech"]),
            (.storage, ["synology", "qnap", "western digital", "seagate", "buffalo", "asustor", "drobo"]),
            (.printer, ["brother", "seiko epson", "epson", "canon", "lexmark", "kyocera", "xerox", "ricoh", "konica", "oki data", "zebra"]),
            (.speaker, ["sonos", "bose", "harman", "denon", "bang & olufsen", "yamaha", "amazon"]),
            (.television, ["roku", "lg electronics", "sony", "tcl", "hisense", "vizio", "tp vision", "panasonic", "sharp"]),
            (.smartHome, ["signify", "philips lighting", "nest labs", "tuya", "espressif", "shelly", "allterco", "roborock", "irobot", "ring", "tado", "ikea", "netatmo", "ecobee", "wyze", "xiaomi", "beijing roborock", "sonoff", "itead", "homewizard", "lumi", "aqara", "belkin"]),
            (.board, ["raspberry", "arduino", "particle", "pine64", "beagle"]),
            (.computer, ["dell", "lenovo", "hewlett packard", "hp inc", "intel corp", "micro-star", "gigabyte", "asrock", "microsoft", "framework", "acer", "razer", "vmware", "supermicro"]),
        ]
        return rules.first { rule in rule.1.contains { mentions(vendor, $0) } }?.0
    }

    private static func fromPorts(_ ports: Set<UInt16>, vendorName: String) -> DeviceKind? {
        if !ports.isDisjoint(with: [9100, 631, 515]) { return .printer }
        if ports.contains(62078) { return .phone }
        // Before the rules below: a Mac that shares files also listens on 5000 and 7000 (its
        // AirPlay receiver), which would otherwise make it a NAS or a television.
        if vendorName.contains("apple") && !ports.isDisjoint(with: [22, 88, 445]) { return .computer }
        if !ports.isDisjoint(with: [5000, 5001]) && !ports.isDisjoint(with: [445, 548, 2049]) { return .storage }
        if !ports.isDisjoint(with: [8009, 7000, 8008]) { return .television }
        if !ports.isDisjoint(with: [3389, 5900, 548]) || ports.isSuperset(of: [22, 445]) { return .computer }
        if ports.contains(1883) || ports.contains(8123) { return .smartHome }
        return nil
    }
}
