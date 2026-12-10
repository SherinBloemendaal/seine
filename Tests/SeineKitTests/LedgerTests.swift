import Foundation
import Testing
@testable import SeineKit

@Suite("Merging what is learned into devices")
struct DeviceLedgerTests {
    let start = ContinuousClock.now
    let day = Date(timeIntervalSince1970: 1_800_000_000)
    let router = IPv4Address(192, 168, 1, 1)
    let phone = IPv4Address(192, 168, 1, 23)
    let routerMAC = MACAddress(bytes: [0xA4, 0x83, 0xE7, 1, 2, 3])
    let phoneMAC = MACAddress(bytes: [0xDA, 0xA1, 0x19, 4, 5, 6])
    let web = PortService(port: 80, name: "http")
    let ssh = PortService(port: 22, name: "ssh")

    func ledger(interval: Duration = .milliseconds(300)) -> DeviceLedger {
        DeviceLedger(context: DeviceLedger.Context(
            vendors: VendorTable(text: "A483E7\tApple, Inc."),
            gateways: [router],
            updateInterval: interval
        ))
    }

    func at(_ milliseconds: Int) -> ContinuousClock.Instant {
        start + .milliseconds(milliseconds)
    }

    @Test("a ping reply finds a device")
    func foundByPing() throws {
        var ledger = ledger()
        let foundResult = ledger.record(.pingReply(roundTrip: .milliseconds(4)), for: router, at: at(0), date: day)
        let found = try #require(foundResult)
        #expect(found == Device(address: router, roundTripTime: .milliseconds(4), isGateway: true, firstSeen: day, lastSeen: day))
        #expect(found.id == router)
        #expect(ledger.devices == [router: found])
        // Being found is not an update.
        #expect(ledger.dueUpdates(at: at(1000)).isEmpty)
    }

    @Test("an ARP entry finds a device that does not answer ping, with its vendor")
    func foundByARP() throws {
        var ledger = ledger()
        let mac = try #require(routerMAC)
        let foundResult = ledger.record(.neighbour(mac), for: router, at: at(0), date: day)
        let found = try #require(foundResult)
        #expect(found.mac == mac)
        #expect(found.vendor == .named("Apple, Inc."))
        #expect(found.roundTripTime == nil)

        let privateMAC = try #require(phoneMAC)
        let phoneFoundResult = ledger.record(.neighbour(privateMAC), for: phone, at: at(0), date: day)
        let phoneFound = try #require(phoneFoundResult)
        #expect(phoneFound.vendor == .privateAddress)
        #expect(!phoneFound.isGateway)
    }

    @Test("this Mac is a device, with the address of its interface")
    func thisMac() throws {
        var ledger = ledger()
        let mac = try #require(routerMAC)
        let foundResult = ledger.record(.thisMac(mac), for: phone, at: at(0), date: day)
        let found = try #require(foundResult)
        #expect(found.isThisMac)
        #expect(found.mac == mac)
        var bare = self.ledger()
        let bareFound = bare.record(.thisMac(nil), for: phone, at: at(0), date: day)
        #expect(bareFound != nil)
        #expect(bareFound?.mac == nil)
        // Found by ping first, recognised as this Mac after.
        var late = self.ledger()
        _ = late.record(.pingReply(roundTrip: .zero), for: phone, at: at(0), date: day)
        #expect(late.record(.thisMac(mac), for: phone, at: at(1), date: day) == nil)
        #expect(late.devices[phone]?.isThisMac == true)
    }

    @Test("a name, a port or a Bonjour service alone does not make a device")
    func enrichmentAloneFindsNothing() {
        var ledger = ledger()
        #expect(ledger.record(.hostname("ghost.lan"), for: phone, at: at(0), date: day) == nil)
        #expect(ledger.record(.openPort(web), for: phone, at: at(0), date: day) == nil)
        #expect(ledger.record(.bonjour(BonjourService(type: "_http._tcp", name: "Ghost"), hostname: nil), for: phone, at: at(0), date: day) == nil)
        #expect(ledger.devices.isEmpty)
        #expect(ledger.dueUpdates(at: at(1000), force: true).isEmpty)
    }

    @Test("what Bonjour said before the device was found is attached when it is found")
    func bonjourWaits() throws {
        var ledger = ledger()
        let airplay = BonjourService(type: "_airplay._tcp", name: "Living Room")
        let raop = BonjourService(type: "_raop._tcp", name: "Living Room")
        _ = ledger.record(.bonjour(raop, hostname: "tv.local"), for: phone, at: at(0), date: day)
        _ = ledger.record(.bonjour(airplay, hostname: nil), for: phone, at: at(0), date: day)
        let foundResult = ledger.record(.pingReply(roundTrip: .milliseconds(2)), for: phone, at: at(5), date: day)
        let found = try #require(foundResult)
        #expect(found.services == [airplay, raop])
        #expect(found.hostname == "tv.local")
        #expect(found.name == "tv.local")
    }

    @Test("everything learned later is merged into the same device")
    func merges() throws {
        var ledger = ledger()
        let mac = try #require(routerMAC)
        let later = day.addingTimeInterval(5)
        _ = ledger.record(.pingReply(roundTrip: .milliseconds(4)), for: router, at: at(0), date: day)
        #expect(ledger.record(.neighbour(mac), for: router, at: at(10), date: later) == nil)
        _ = ledger.record(.openPort(web), for: router, at: at(20), date: later)
        _ = ledger.record(.openPort(ssh), for: router, at: at(30), date: later)
        _ = ledger.record(.openPort(web), for: router, at: at(40), date: later)
        _ = ledger.record(.hostname("router.lan"), for: router, at: at(50), date: later)
        let http = BonjourService(type: "_http._tcp", name: "Router")
        _ = ledger.record(.bonjour(http, hostname: "router.local"), for: router, at: at(60), date: later)
        _ = ledger.record(.bonjour(http, hostname: "router.local"), for: router, at: at(70), date: later)

        #expect(ledger.devices[router] == Device(
            address: router,
            mac: mac,
            vendor: .named("Apple, Inc."),
            hostname: "router.lan",
            services: [http],
            openPorts: [ssh, web],
            roundTripTime: .milliseconds(4),
            isGateway: true,
            firstSeen: day,
            lastSeen: later
        ))
    }

    @Test("the name from DNS wins over the one from Bonjour, whichever comes first")
    func hostnamePrecedence() {
        let service = BonjourService(type: "_smb._tcp", name: "NAS")
        var dnsFirst = ledger()
        _ = dnsFirst.record(.pingReply(roundTrip: .zero), for: phone, at: at(0), date: day)
        _ = dnsFirst.record(.hostname("nas.lan"), for: phone, at: at(1), date: day)
        _ = dnsFirst.record(.bonjour(service, hostname: "nas.local"), for: phone, at: at(2), date: day)
        #expect(dnsFirst.devices[phone]?.hostname == "nas.lan")

        var bonjourFirst = ledger()
        _ = bonjourFirst.record(.pingReply(roundTrip: .zero), for: phone, at: at(0), date: day)
        _ = bonjourFirst.record(.bonjour(service, hostname: "nas.local"), for: phone, at: at(1), date: day)
        #expect(bonjourFirst.devices[phone]?.hostname == "nas.local")
        _ = bonjourFirst.record(.hostname("nas.lan"), for: phone, at: at(2), date: day)
        #expect(bonjourFirst.devices[phone]?.hostname == "nas.lan")

        var nameless = ledger()
        _ = nameless.record(.pingReply(roundTrip: .zero), for: phone, at: at(0), date: day)
        _ = nameless.record(.bonjour(service, hostname: nil), for: phone, at: at(1), date: day)
        #expect(nameless.devices[phone]?.hostname == nil)
        #expect(nameless.devices[phone]?.name == "NAS")
    }

    @Test("a burst of changes becomes one update, and the next one waits for the interval")
    func coalescing() throws {
        var ledger = ledger(interval: .milliseconds(300))
        _ = ledger.record(.pingReply(roundTrip: .zero), for: router, at: at(0), date: day)
        _ = ledger.record(.openPort(ssh), for: router, at: at(10), date: day)
        _ = ledger.record(.openPort(web), for: router, at: at(20), date: day)
        _ = ledger.record(.hostname("router.lan"), for: router, at: at(30), date: day)
        // Too soon after the device was reported as found.
        #expect(ledger.dueUpdates(at: at(100)).isEmpty)
        #expect(ledger.dueUpdates(at: at(299)).isEmpty)
        let update = ledger.dueUpdates(at: at(300))
        #expect(update.count == 1)
        #expect(update.first?.openPorts == [ssh, web])
        #expect(update.first?.hostname == "router.lan")
        // Told once.
        #expect(ledger.dueUpdates(at: at(700)).isEmpty)

        // The interval counts from the last report, not from the change.
        _ = ledger.record(.openPort(PortService(port: 443, name: "https")), for: router, at: at(310), date: day)
        #expect(ledger.dueUpdates(at: at(599)).isEmpty)
        #expect(ledger.dueUpdates(at: at(600)).map(\.openPorts.count) == [3])
    }

    @Test("over a second of constant change a device is reported only a few times")
    func updateRate() {
        var ledger = ledger(interval: .milliseconds(300))
        _ = ledger.record(.pingReply(roundTrip: .zero), for: router, at: at(0), date: day)
        var updates = 0
        for millisecond in 1...1000 {
            _ = ledger.record(.openPort(PortService(port: UInt16(millisecond), name: "")), for: router, at: at(millisecond), date: day)
            updates += ledger.dueUpdates(at: at(millisecond)).count
        }
        #expect(updates == 3)
        #expect(ledger.dueUpdates(at: at(1001), force: true).first?.openPorts.count == 1000)
    }

    @Test("forcing tells everything that is left, in address order")
    func force() {
        var ledger = ledger()
        _ = ledger.record(.pingReply(roundTrip: .zero), for: phone, at: at(0), date: day)
        _ = ledger.record(.pingReply(roundTrip: .zero), for: router, at: at(0), date: day)
        _ = ledger.record(.openPort(web), for: phone, at: at(1), date: day)
        _ = ledger.record(.openPort(web), for: router, at: at(1), date: day)
        #expect(ledger.dueUpdates(at: at(2)).isEmpty)
        #expect(ledger.dueUpdates(at: at(2), force: true).map(\.address) == [router, phone])
        #expect(ledger.dueUpdates(at: at(3), force: true).isEmpty)
    }

    @Test("being seen again, or learning the same thing twice, is not an update")
    func noChangeNoUpdate() throws {
        var ledger = ledger()
        let mac = try #require(routerMAC)
        let later = day.addingTimeInterval(9)
        _ = ledger.record(.neighbour(mac), for: router, at: at(0), date: day)
        _ = ledger.record(.neighbour(mac), for: router, at: at(10), date: later)
        _ = ledger.record(.pingReply(roundTrip: .milliseconds(3)), for: router, at: at(20), date: later)
        #expect(ledger.dueUpdates(at: at(1000)).count == 1)
        _ = ledger.record(.neighbour(mac), for: router, at: at(1010), date: later.addingTimeInterval(1))
        _ = ledger.record(.pingReply(roundTrip: .milliseconds(3)), for: router, at: at(1020), date: later.addingTimeInterval(1))
        #expect(ledger.dueUpdates(at: at(5000), force: true).isEmpty)
        // The date itself is kept up to date all the same.
        #expect(ledger.devices[router]?.lastSeen == later.addingTimeInterval(1))
        #expect(ledger.devices[router]?.firstSeen == day)
    }

    @Test("a device that changes its MAC address gets the vendor of the new one")
    func macChange() throws {
        var ledger = ledger()
        _ = ledger.record(.neighbour(try #require(routerMAC)), for: router, at: at(0), date: day)
        _ = ledger.record(.neighbour(try #require(phoneMAC)), for: router, at: at(1), date: day)
        #expect(ledger.devices[router]?.vendor == .privateAddress)
        _ = ledger.record(.neighbour(try #require(MACAddress("00:50:56:00:00:01"))), for: router, at: at(2), date: day)
        #expect(ledger.devices[router]?.vendor == nil)
    }
}
