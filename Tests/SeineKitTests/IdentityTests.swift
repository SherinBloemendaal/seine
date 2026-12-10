import Darwin
import Foundation
import Testing
@testable import SeineKit

@Suite("Asking a device for its name and services over mDNS")
struct MDNSProbeTests {
    static let phone = IPv4Address(10, 20, 0, 145)

    static func pointer(_ target: String, owner: String? = nil, recordClass: UInt16 = 1) -> WireRecord {
        WireRecord(type: 12, recordClass: recordClass, data: wireName(target), name: owner)
    }

    @Test("the questions ask for a unicast answer, for the address written backwards")
    func questions() throws {
        #expect(MDNSProbe.reverseName(of: Self.phone) == "145.0.20.10.in-addr.arpa")
        let query = try #require(MDNSProbe.nameQuery(for: Self.phone, id: 7))
        let parsed = try #require(DNSMessage.parse(query))
        #expect(parsed.id == 7)
        #expect(!parsed.isResponse)
        #expect(parsed.question == DNSQuestion(name: "145.0.20.10.in-addr.arpa", type: 12, recordClass: 0x8001))
        let typesQuery = try #require(MDNSProbe.typesQuery(id: 8))
        let types = try #require(DNSMessage.parse(typesQuery))
        #expect(types.question == DNSQuestion(name: "_services._dns-sd._udp.local", type: 12, recordClass: 0x8001))
    }

    @Test("the name in the answer is read, with or without the cache bit in its class", arguments: [UInt16(1), 0x8001])
    func name(recordClass: UInt16) throws {
        let query = try #require(MDNSProbe.nameQuery(for: Self.phone, id: 7))
        let answer = dnsReply(to: query, records: [Self.pointer("iPhone.local", recordClass: recordClass)])
        #expect(MDNSProbe.hostname(in: answer, id: 7, address: Self.phone) == "iPhone.local")
    }

    @Test("an answer to another question, about another address or with an error gives no name")
    func noName() throws {
        let query = try #require(MDNSProbe.nameQuery(for: Self.phone, id: 7))
        let answer = dnsReply(to: query, records: [Self.pointer("iPhone.local")])
        #expect(MDNSProbe.hostname(in: answer, id: 8, address: Self.phone) == nil)
        #expect(MDNSProbe.hostname(in: answer, id: 7, address: IPv4Address(10, 20, 0, 90)) == nil)
        #expect(MDNSProbe.hostname(in: dnsReply(to: query, records: [Self.pointer("iPhone.local")], code: 3), id: 7, address: Self.phone) == nil)
        #expect(MDNSProbe.hostname(in: dnsReply(to: query), id: 7, address: Self.phone) == nil)
        #expect(MDNSProbe.hostname(in: query, id: 7, address: Self.phone) == nil)
        #expect(MDNSProbe.hostname(in: [1, 2, 3], id: 7, address: Self.phone) == nil)
    }

    @Test("the service types are read, sorted, without what is not a type")
    func types() throws {
        let query = try #require(MDNSProbe.typesQuery(id: 9))
        let answer = dnsReply(to: query, records: [
            Self.pointer("_companion-link._tcp.local"),
            Self.pointer("_AirPlay._tcp.local"),
            Self.pointer("_airplay._tcp.local"),
            Self.pointer("_sleep-proxy._udp.local"),
            Self.pointer("not-a-type.local"),
            Self.pointer("_x._tcp.example.com"),
            Self.pointer("_other._tcp.local", owner: "something.else.local"),
        ])
        #expect(MDNSProbe.serviceTypes(in: answer, id: 9) == ["_airplay._tcp", "_companion-link._tcp", "_sleep-proxy._udp"])
        #expect(MDNSProbe.serviceTypes(in: dnsReply(to: query), id: 9) == [])
        #expect(MDNSProbe.serviceTypes(in: answer, id: 10) == nil)
    }

    @Test("a device that lists hundreds of types is cut off")
    func manyTypes() throws {
        let query = try #require(MDNSProbe.typesQuery(id: 9))
        let answer = dnsReply(to: query, records: (0..<200).map { Self.pointer("_t\($0)._tcp.local") })
        #expect(MDNSProbe.serviceTypes(in: answer, id: 9)?.count == MDNSProbe.maximumTypes)
    }
}

@Suite("mDNS questions against the real system")
struct MDNSIntegrationTests {
    static let loopback = IPv4Address(127, 0, 0, 1)

    @Test("both questions over loopback UDP are answered", .enabled(if: Environment.allowsDatagrams, "this environment forbids UDP sockets"))
    func answered() async throws {
        let server = try #require(LoopbackDNSServer { query, _ in
            guard let question = DNSMessage.parse(query)?.question else { return [] }
            if question.name.hasSuffix("in-addr.arpa") {
                return [[9, 9], dnsReply(to: query, records: [MDNSProbeTests.pointer("Living-Room.local")])]
            }
            return [dnsReply(to: query, records: [MDNSProbeTests.pointer("_airplay._tcp.local")])]
        })
        let identity = await SocketMDNS(port: server.port).identity(of: Self.loopback, timeout: .seconds(2))
        await server.stop()
        #expect(identity == MDNSIdentity(hostname: "Living-Room.local", serviceTypes: ["_airplay._tcp"]))
    }

    @Test("a device that answers only the name question is not waited for long", .enabled(if: Environment.allowsDatagrams, "this environment forbids UDP sockets"))
    func nameOnly() async throws {
        let server = try #require(LoopbackDNSServer { query, _ in
            guard let question = DNSMessage.parse(query)?.question, question.name.hasSuffix("in-addr.arpa") else { return [] }
            return [dnsReply(to: query, records: [MDNSProbeTests.pointer("Android.local")])]
        })
        let started = ContinuousClock.now
        let identity = await SocketMDNS(port: server.port).identity(of: Self.loopback, timeout: .seconds(5))
        await server.stop()
        #expect(identity == MDNSIdentity(hostname: "Android.local"))
        #expect(started.duration(to: .now) < .seconds(3))
    }

    @Test("a device that stays silent gives nothing after the timeout", .enabled(if: Environment.allowsDatagrams, "this environment forbids UDP sockets"))
    func silent() async throws {
        let server = try #require(LoopbackDNSServer { _, _ in [] })
        let identity = await SocketMDNS(port: server.port).identity(of: Self.loopback, timeout: .milliseconds(150))
        await server.stop()
        #expect(identity == nil)
    }
}

@Suite("UPnP: the search answer and the device description")
struct SSDPTests {
    static let tv = IPv4Address(192, 168, 1, 84)

    static func answer(_ location: String, status: String = "HTTP/1.1 200 OK") -> [UInt8] {
        Array("\(status)\r\nCACHE-CONTROL: max-age=1800\r\nLocation:  \(location)\r\nST: upnp:rootdevice\r\n\r\n".utf8)
    }

    @Test("the search is a well-formed question for root devices")
    func search() {
        let text = String(decoding: SSDP.search, as: UTF8.self)
        #expect(text.hasPrefix("M-SEARCH * HTTP/1.1\r\n"))
        #expect(text.contains("MAN: \"ssdp:discover\"\r\n"))
        #expect(text.contains("ST: upnp:rootdevice\r\n"))
        #expect(text.hasSuffix("\r\n\r\n"))
    }

    @Test("the place of the description is taken from the answer")
    func location() {
        #expect(SSDP.location(in: Self.answer("http://192.168.1.84:9197/dmr"), from: Self.tv)?.absoluteString == "http://192.168.1.84:9197/dmr")
    }

    @Test("a description that is elsewhere, not plain HTTP, or in something that is no answer is refused", arguments: [
        answer("http://192.168.1.1/desc.xml"),
        answer("http://example.com/desc.xml"),
        answer("https://192.168.1.84/desc.xml"),
        answer("file:///etc/passwd"),
        answer("http://192.168.1.84/desc.xml", status: "HTTP/1.1 404 Not Found"),
        answer("http://192.168.1.84/desc.xml", status: "NOTIFY * HTTP/1.1"),
        Array("HTTP/1.1 200 OK\r\nST: upnp:rootdevice\r\n\r\n".utf8),
        [0xFF, 0x00, 0x12],
        [],
    ])
    func refused(answer: [UInt8]) {
        #expect(SSDP.location(in: answer, from: Self.tv) == nil)
    }

    @Test("the first device of a description is read")
    func description() {
        let xml = """
        <?xml version="1.0"?>
        <root xmlns="urn:schemas-upnp-org:device-1-0"><device>
          <deviceType>urn:schemas-upnp-org:device:MediaRenderer:1</deviceType>
          <friendlyName>  [TV] Samsung &amp; Sons
             Woonkamer </friendlyName>
          <manufacturer><![CDATA[Samsung Electronics]]></manufacturer>
          <modelName>UE55RU7170</modelName>
          <deviceList><device><friendlyName>Inner</friendlyName></device></deviceList>
        </device></root>
        """
        #expect(SSDP.description(in: xml) == UPnPDescription(
            friendlyName: "[TV] Samsung & Sons Woonkamer",
            manufacturer: "Samsung Electronics",
            modelName: "UE55RU7170",
            deviceType: "urn:schemas-upnp-org:device:MediaRenderer:1"
        ))
    }

    @Test("what is missing, empty or broken stays empty, and a long text is cut")
    func broken() {
        #expect(SSDP.description(in: "").isEmpty)
        #expect(SSDP.description(in: "<friendlyName></friendlyName><modelName>   </modelName><manufacturer>Open").isEmpty)
        #expect(SSDP.value(of: "modelName", in: "<modelName>\(String(repeating: "x", count: 500))</modelName>")?.count == 120)
    }
}

@Suite("What the new clues do to a device and its kind")
struct IdentityLedgerTests {
    let start = ContinuousClock.now
    let day = Date(timeIntervalSince1970: 1_800_000_000)
    let phone = IPv4Address(192, 168, 1, 23)

    func ledger() -> DeviceLedger {
        DeviceLedger(context: DeviceLedger.Context(vendors: NoVendors(), gateways: [], updateInterval: .zero))
    }

    @Test("a name the device gave fills an empty place and never replaces a name")
    func announcedName() {
        var ledger = ledger()
        _ = ledger.record(.pingReply(roundTrip: .milliseconds(4)), for: phone, at: start, date: day)
        _ = ledger.record(.announcedName("iPhone.local"), for: phone, at: start, date: day)
        #expect(ledger.devices[phone]?.hostname == "iPhone.local")
        _ = ledger.record(.announcedName("Other.local"), for: phone, at: start, date: day)
        #expect(ledger.devices[phone]?.hostname == "iPhone.local")
        _ = ledger.record(.hostname("lotte.fritz.box"), for: phone, at: start, date: day)
        #expect(ledger.devices[phone]?.hostname == "lotte.fritz.box")
    }

    @Test("a listed type has no name until an instance of it is heard")
    func serviceTypes() {
        var ledger = ledger()
        _ = ledger.record(.pingReply(roundTrip: .milliseconds(4)), for: phone, at: start, date: day)
        _ = ledger.record(.bonjour(BonjourService(type: "_raop._tcp", name: "Keuken"), hostname: nil), for: phone, at: start, date: day)
        _ = ledger.record(.serviceTypes(["_airplay._tcp", "_raop._tcp"]), for: phone, at: start, date: day)
        #expect(ledger.devices[phone]?.services == [BonjourService(type: "_airplay._tcp", name: ""), BonjourService(type: "_raop._tcp", name: "Keuken")])
        // The nameless type does not name the device.
        #expect(ledger.devices[phone]?.name == "Keuken")
        _ = ledger.record(.bonjour(BonjourService(type: "_airplay._tcp", name: "Keuken"), hostname: nil), for: phone, at: start, date: day)
        #expect(ledger.devices[phone]?.services.map(\.name) == ["Keuken", "Keuken"])
    }

    @Test("a UPnP description waits for the device, names it when nothing else does, and proves nothing alone")
    func upnp() throws {
        var ledger = ledger()
        let description = UPnPDescription(friendlyName: "Woonkamer TV", manufacturer: "Samsung Electronics", modelName: "UE55", deviceType: "urn:schemas-upnp-org:device:MediaRenderer:1")
        #expect(ledger.record(.upnp(description), for: phone, at: start, date: day) == nil)
        #expect(ledger.devices.isEmpty)
        #expect(ledger.record(.timeToLive(64), for: phone, at: start, date: day) == nil)
        let foundResult = ledger.record(.pingReply(roundTrip: .milliseconds(4)), for: phone, at: start, date: day)
        let found = try #require(foundResult)
        #expect(found.description == description)
        #expect(found.name == "Woonkamer TV")
        #expect(found.kind == .television)
        // The time to live came before the device and is not kept.
        #expect(found.timeToLive == nil)
        _ = ledger.record(.timeToLive(128), for: phone, at: start, date: day)
        #expect(ledger.devices[phone]?.timeToLive == 128)
    }

    struct Guess: Sendable, CustomTestStringConvertible {
        var what: String
        var hostname: String?
        var types: [String] = []
        var vendor: Vendor?
        var ports: [UInt16] = []
        var description: UPnPDescription?
        var timeToLive: Int?
        var kind: DeviceKind
        var evidence: KindEvidence?

        var testDescription: String { what }
    }

    @Test("the kind and what it rests on", arguments: [
        Guess(what: "a phone that gave its name when asked", hostname: "iPhone.local", vendor: .privateAddress, kind: .phone, evidence: .name),
        Guess(what: "a device that listed AirPlay when asked", types: ["_airplay._tcp"], vendor: .privateAddress, kind: .television, evidence: .services),
        Guess(what: "a television by its UPnP type", description: UPnPDescription(friendlyName: "Woonkamer", deviceType: "urn:schemas-upnp-org:device:MediaRenderer:1"), kind: .television, evidence: .description),
        Guess(what: "a speaker by its UPnP name, though its type is a renderer", description: UPnPDescription(friendlyName: "Sonos Keuken", deviceType: "urn:schemas-upnp-org:device:MediaRenderer:1"), kind: .speaker, evidence: .description),
        Guess(what: "a router by its UPnP type", description: UPnPDescription(deviceType: "urn:schemas-upnp-org:device:InternetGatewayDevice:2"), kind: .router, evidence: .description),
        Guess(what: "a NAS by the maker it names itself", vendor: .privateAddress, description: UPnPDescription(manufacturer: "Synology Inc", deviceType: "urn:schemas-upnp-org:device:Basic:1"), kind: .storage, evidence: .description),
        Guess(what: "a maker from the address wins over the one a device names", vendor: .named("Brother Industries"), description: UPnPDescription(manufacturer: "Synology"), kind: .printer, evidence: .manufacturer),
        Guess(what: "a Windows computer by how it answers", timeToLive: 128, kind: .computer, evidence: .system),
        Guess(what: "a Windows laptop with a private address", vendor: .privateAddress, timeToLive: 127, kind: .computer, evidence: .system),
        Guess(what: "a private address that answers like a phone", vendor: .privateAddress, timeToLive: 64, kind: .phone, evidence: .privateAddress),
        Guess(what: "a private address that answers nothing", vendor: .privateAddress, kind: .phone, evidence: .privateAddress),
        Guess(what: "network gear that only answers ping", timeToLive: 255, kind: .unknown, evidence: nil),
        Guess(what: "a device that answers like Linux and shows nothing", timeToLive: 64, kind: .unknown, evidence: nil),
        Guess(what: "open ports say more than the system", ports: [9100], timeToLive: 128, kind: .printer, evidence: .openPorts),
    ])
    func guesses(guess: Guess) {
        let result = DeviceKind.guessWithEvidence(
            hostname: guess.hostname,
            serviceTypes: guess.types,
            vendor: guess.vendor,
            openPorts: guess.ports,
            isGateway: false,
            isThisMac: false,
            description: guess.description,
            timeToLive: guess.timeToLive
        )
        #expect(result.kind == guess.kind)
        #expect(result.evidence == guess.evidence)
    }

    @Test("the router and this Mac are known by their place", arguments: [(true, false, DeviceKind.router), (false, true, .computer)])
    func role(isGateway: Bool, isThisMac: Bool, kind: DeviceKind) {
        let result = DeviceKind.guessWithEvidence(hostname: nil, serviceTypes: [], vendor: nil, openPorts: [], isGateway: isGateway, isThisMac: isThisMac)
        #expect(result.kind == kind)
        #expect(result.evidence == .role)
    }

    @Test("what a packet started with", arguments: [(1, 64), (64, 64), (65, 128), (128, 128), (129, 255), (255, 255)])
    func initial(received: Int, started: Int) {
        #expect(DeviceKind.initialTimeToLive(received) == started)
    }
}

@Suite("A scan that asks the devices it finds")
struct IdentityScanTests {
    @Test("names, types and descriptions reach the devices, and only those of this network")
    func enriched() async throws {
        var network = try Home.network()
        network.mdns = FakeMDNS(identities: [
            Home.tv: MDNSIdentity(hostname: "Woonkamer.local", serviceTypes: ["_airplay._tcp", "_raop._tcp"]),
            Home.nas: MDNSIdentity(hostname: "ignored.local", serviceTypes: []),
        ])
        let description = UPnPDescription(friendlyName: "DiskStation", manufacturer: "Synology Inc", modelName: "DS220+")
        network.upnp = FakeUPnP(known: [
            UPnPSighting(address: Home.nas, description: description),
            UPnPSighting(address: IPv4Address(10, 0, 0, 13), description: description),
            UPnPSighting(address: IPv4Address(192, 168, 1, 1), description: description),
        ])
        let subnet = try #require(Home.subnet)
        let report = await collect(network.scanner.scan(subnet, options: FakeNetwork.quickOptions))
        let devices = report.devices
        #expect(report.summary?.devicesFound == 4)
        let tv = try #require(devices[Home.tv])
        #expect(tv.services.map(\.type) == ["_airplay._tcp", "_raop._tcp"])
        let nas = try #require(devices[Home.nas])
        #expect(nas.description == description)
        // The NAS has a DNS name, which the name it gave when asked does not replace.
        #expect(nas.hostname != "ignored.local")
    }

    @Test("switched off, nobody is asked and nothing is searched")
    func off() async throws {
        var network = try Home.network()
        network.mdns = FakeMDNS(identities: [Home.nas: MDNSIdentity(hostname: nil, serviceTypes: ["_nfs._tcp"])])
        network.upnp = FakeUPnP(known: [UPnPSighting(address: Home.nas, description: UPnPDescription(modelName: "DS220+"))])
        var options = FakeNetwork.quickOptions
        options.asksDevices = false
        options.searchesUPnP = false
        let subnet = try #require(Home.subnet)
        let report = await collect(network.scanner.scan(subnet, options: options))
        let nas = try #require(report.devices[Home.nas])
        #expect(nas.description == nil)
        #expect(!nas.services.map(\.type).contains("_nfs._tcp"))
    }
}
