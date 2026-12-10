import Foundation
import Testing
@testable import SeineKit

@Suite("Guessing what kind of device something is")
struct DeviceKindTests {
    struct Case: Sendable, CustomTestStringConvertible {
        var what: String
        var hostname: String?
        var types: [String] = []
        var names: [String] = []
        var vendor: Vendor?
        var ports: [UInt16] = []
        var isGateway = false
        var isThisMac = false
        var kind: DeviceKind

        var testDescription: String { what }
    }

    static let apple = Vendor.named("Apple, Inc.")

    static let devices: [Case] = [
        Case(what: "the router, known as the gateway", hostname: "fritz.box", vendor: .named("AVM GmbH"), ports: [53, 80, 443], isGateway: true, kind: .router),
        Case(what: "a gateway nothing else is known about", isGateway: true, kind: .router),
        Case(what: "a gateway that is a Mac sharing its internet", hostname: "Mac-mini.local", vendor: apple, isGateway: true, kind: .router),
        Case(what: "this Mac", hostname: "MacBook-Pro-van-Sanne.local", types: ["_airplay._tcp", "_raop._tcp"], vendor: apple, isThisMac: true, kind: .computer),
        Case(what: "this Mac when it is also the gateway", isGateway: true, isThisMac: true, kind: .computer),
        Case(what: "an iPhone by its name", hostname: "iPhone-van-Lotte.local", vendor: .privateAddress, kind: .phone),
        Case(what: "an iPhone by its sync port", vendor: .privateAddress, ports: [62078], kind: .phone),
        Case(what: "an iPad by its name", hostname: "iPad-van-Tom.local", vendor: .privateAddress, kind: .tablet),
        Case(what: "an Apple TV by its name", hostname: "Apple-TV-Woonkamer.local", types: ["_airplay._tcp", "_raop._tcp", "_companion-link._tcp"], vendor: apple, kind: .television),
        Case(what: "an Apple TV by its service name", types: ["_airplay._tcp", "_companion-link._tcp"], names: ["Apple TV"], vendor: apple, kind: .television),
        Case(what: "an Apple TV by its services", hostname: "Woonkamer.local", types: ["_airplay._tcp", "_raop._tcp", "_mediaremotetv._tcp", "_companion-link._tcp"], names: ["Woonkamer"], vendor: apple, kind: .television),
        Case(what: "a television that only takes AirPlay", hostname: "Woonkamer.local", types: ["_airplay._tcp"], names: ["Woonkamer"], kind: .television),
        Case(what: "a Chromecast by its service", types: ["_googlecast._tcp"], vendor: .named("Google, Inc."), kind: .television),
        Case(what: "a Sonos by its name", hostname: "Sonos-542A1B3C4D5E.local", kind: .speaker),
        Case(what: "a Sonos by its service, also when it takes AirPlay", hostname: "Keuken.local", types: ["_sonos._tcp", "_airplay._tcp", "_raop._tcp", "_spotify-connect._tcp"], names: ["Keuken"], kind: .speaker),
        Case(what: "a Sonos by its vendor", vendor: .named("Sonos, Inc."), kind: .speaker),
        Case(what: "a HomePod by its name", hostname: "HomePod-Keuken.local", types: ["_airplay._tcp", "_raop._tcp", "_companion-link._tcp", "_hap._tcp"], vendor: apple, kind: .speaker),
        Case(what: "a HomePod by its service name", hostname: "Slaapkamer.local", types: ["_airplay._tcp", "_raop._tcp"], names: ["HomePod Slaapkamer"], vendor: apple, kind: .speaker),
        Case(what: "a speaker that only takes AirPlay audio", types: ["_raop._tcp"], kind: .speaker),
        Case(what: "a Hue bridge by its service", types: ["_hue._tcp"], kind: .smartHome),
        Case(what: "a Hue bridge by its name", hostname: "Philips-hue.lan", kind: .smartHome),
        Case(what: "a Hue bridge by its vendor", vendor: .named("Signify B.V."), ports: [80, 443], kind: .smartHome),
        Case(what: "an older Hue bridge by its vendor", vendor: .named("Philips Lighting BV"), kind: .smartHome),
        Case(what: "a HomeKit accessory", types: ["_hap._tcp"], vendor: .named("Espressif Inc."), kind: .smartHome),
        Case(what: "a Brother printer by its print service", hostname: "BRW1234567890AB.local", types: ["_ipp._tcp", "_http._tcp", "_pdl-datastream._tcp"], names: ["Brother HL-L2350DW series"], vendor: .named("Brother Industries, Ltd."), kind: .printer),
        Case(what: "a printer by its print service alone", types: ["_ipp._tcp"], kind: .printer),
        Case(what: "a printer by port 9100", ports: [80, 9100], kind: .printer),
        Case(what: "a Brother printer by its vendor", vendor: .named("Brother Industries, Ltd."), kind: .printer),
        Case(what: "a Synology by its vendor", vendor: .named("Synology Incorporated"), ports: [22, 445, 5000, 5001], kind: .storage),
        Case(what: "a Synology by its name", hostname: "DS218plus.local", kind: .storage),
        Case(what: "a NAS by its name", hostname: "nas.lan", kind: .storage),
        Case(what: "a NAS by its ports", ports: [445, 5000], kind: .storage),
        Case(what: "a Raspberry Pi by its vendor", vendor: .named("Raspberry Pi Trading Ltd"), ports: [22], kind: .board),
        Case(what: "a Raspberry Pi by its name", hostname: "raspberrypi.local", types: ["_ssh._tcp"], kind: .board),
        Case(what: "a Windows computer by its name", hostname: "DESKTOP-7QK2", ports: [135, 445, 3389], kind: .computer),
        Case(what: "a computer by remote desktop", ports: [3389], kind: .computer),
        Case(what: "a Mac that shares its screen", hostname: "Studio.local", types: ["_ssh._tcp", "_smb._tcp", "_rfb._tcp", "_airplay._tcp", "_raop._tcp", "_companion-link._tcp"], vendor: apple, kind: .computer),
        Case(what: "a Mac that shares files, by its ports, though its AirPlay ports are open too", vendor: apple, ports: [22, 445, 5000, 7000], kind: .computer),
        Case(what: "a private address with nothing known, most likely a phone", vendor: .privateAddress, kind: .phone),
        Case(what: "a device nothing at all is known about", kind: .unknown),
        Case(what: "a device with only a web page", vendor: .named("Shenzhen Something Co., Ltd."), ports: [80], kind: .unknown),
        // Short words of a rule only count at the start of a part of a name.
        Case(what: "a MacBook whose owner is called Jonas, not a NAS", hostname: "MacBook-van-Jonas.local", kind: .computer),
        Case(what: "an iMac whose owner is called Ernest, not a Nest", hostname: "Ernests-iMac.local", kind: .computer),
        Case(what: "a Wi-Fi module of Murata, which is not a Ring doorbell", vendor: .named("Murata Manufacturing Co., Ltd."), kind: .unknown),
        Case(what: "a camera of Intelbras, which is not an Intel computer", vendor: .named("Intelbras"), kind: .unknown),
        Case(what: "an Intel network card", vendor: .named("Intel Corporate"), kind: .computer),
        Case(what: "a Ring doorbell by its vendor", vendor: .named("Ring LLC"), kind: .smartHome),
    ]

    @Test("a realistic device", arguments: devices)
    func guess(device: Case) {
        let kind = DeviceKind.guess(
            hostname: device.hostname,
            serviceTypes: device.types,
            serviceNames: device.names,
            vendor: device.vendor,
            openPorts: device.ports,
            isGateway: device.isGateway,
            isThisMac: device.isThisMac
        )
        #expect(kind == device.kind)
    }

    @Test("capitals in names, service types and vendors make no difference")
    func capitals() {
        #expect(DeviceKind.guess(hostname: "IPHONE-VAN-LOTTE", serviceTypes: [], vendor: nil, openPorts: [], isGateway: false, isThisMac: false) == .phone)
        #expect(DeviceKind.guess(hostname: nil, serviceTypes: ["_IPP._TCP"], vendor: nil, openPorts: [], isGateway: false, isThisMac: false) == .printer)
        #expect(DeviceKind.guess(hostname: nil, serviceTypes: [], vendor: .named("SYNOLOGY INCORPORATED"), openPorts: [], isGateway: false, isThisMac: false) == .storage)
    }

    @Test("a word of a rule: long ones anywhere, short ones at the start of a part")
    func mentions() {
        #expect(DeviceKind.mentions("macbook-van-jonas.local", "nas") == false)
        #expect(DeviceKind.mentions("nas.lan", "nas") == true)
        #expect(DeviceKind.mentions("my-nas2", "nas") == true)
        #expect(DeviceKind.mentions("ds218plus.local", "ds2") == true)
        #expect(DeviceKind.mentions("philips-hue", "hue") == true)
        #expect(DeviceKind.mentions("woonkamer-tv", "-tv") == true)
        #expect(DeviceKind.mentions("iphone-van-lotte", "iphone") == true)
        #expect(DeviceKind.mentions("murata manufacturing co., ltd.", "ring") == false)
        #expect(DeviceKind.mentions("ring llc", "ring") == true)
    }

    @Test("a device gets its kind from everything the scan found about it")
    func device() {
        let now = Date()
        var printer = Device(address: IPv4Address(10, 0, 0, 40), firstSeen: now, lastSeen: now)
        #expect(printer.kind == .unknown)
        printer.openPorts = [PortService(port: 9100)]
        #expect(printer.kind == .printer)
        var television = Device(address: IPv4Address(10, 0, 0, 41), firstSeen: now, lastSeen: now)
        television.services = [BonjourService(type: "_airplay._tcp", name: "Apple TV")]
        #expect(television.kind == .television)
        var router = Device(address: IPv4Address(10, 0, 0, 1), isGateway: true, firstSeen: now, lastSeen: now)
        router.hostname = "iphone.lan"
        #expect(router.kind == .router)
        var mac = Device(address: IPv4Address(10, 0, 0, 2), firstSeen: now, lastSeen: now)
        mac.isThisMac = true
        #expect(mac.kind == .computer)
        var pi = Device(address: IPv4Address(10, 0, 0, 3), firstSeen: now, lastSeen: now)
        pi.vendor = .named("Raspberry Pi (Trading) Ltd")
        #expect(pi.kind == .board)
    }

    @Test("the kinds together fill every category")
    func categories() {
        #expect(Set(DeviceKind.allCases.map(\.category)) == Set(DeviceCategory.allCases))
    }
}
