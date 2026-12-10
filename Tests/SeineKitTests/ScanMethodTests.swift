import Testing
@testable import SeineKit

@Suite("The ping plan with a limit on waiting requests")
struct PingPlanLimitTests {
    let start = ContinuousClock.now
    let hosts = (1...6).map { IPv4Address(10, 0, 0, UInt8($0)) }

    func at(_ milliseconds: Int) -> ContinuousClock.Instant {
        start + .milliseconds(milliseconds)
    }

    @Test("no more requests wait for an answer than the limit allows")
    func limit() {
        var plan = PingPlan(hosts: hosts, timeout: .milliseconds(100), retries: 0, sendsPerTick: 10, maximumWaiting: 2)
        #expect(plan.tick(at: at(0)).sends.map(\.address) == [hosts[0], hosts[1]])
        #expect(plan.waitingCount == 2)
        // Both places are taken: nothing goes out, however many the beat would allow.
        #expect(plan.tick(at: at(20)).sends.isEmpty)
        // An answer frees one place.
        #expect(plan.receive(from: hosts[0], sequence: 0, at: at(25)) != nil)
        #expect(plan.waitingCount == 1)
        #expect(plan.tick(at: at(40)).sends.map(\.address) == [hosts[2]])
        // A timeout frees one too.
        let later = plan.tick(at: at(100))
        #expect(later.timedOut == [hosts[1]])
        #expect(later.sends.map(\.address) == [hosts[3]])
        #expect(plan.waitingCount == 2)
    }

    @Test("a retry takes a place like any other request, and the plan still ends")
    func retries() {
        var plan = PingPlan(hosts: Array(hosts.prefix(3)), timeout: .milliseconds(100), retries: 1, sendsPerTick: 10, maximumWaiting: 1)
        var sent: [IPv4Address] = []
        var givenUp: [IPv4Address] = []
        var peak = 0
        var isFinished = false
        for beat in 0..<40 where !isFinished {
            let step = plan.tick(at: at(beat * 20))
            sent += step.sends.map(\.address)
            givenUp += step.timedOut
            peak = max(peak, plan.waitingCount)
            isFinished = step.isFinished
        }
        #expect(isFinished)
        #expect(peak == 1)
        #expect(sent.count == 6)
        #expect(Set(givenUp) == Set(hosts.prefix(3)))
        #expect(plan.waitingCount == 0)
    }

    @Test("an answer to an earlier request of a host that waits for its retry does not free a place twice")
    func lateReply() {
        var plan = PingPlan(hosts: Array(hosts.prefix(2)), timeout: .milliseconds(100), retries: 1, sendsPerTick: 1, maximumWaiting: 4)
        #expect(plan.tick(at: at(0)).sends.count == 1)
        #expect(plan.tick(at: at(20)).sends.count == 1)
        // The first request expires at 100 ms; the host then stands in line for its retry.
        let step = plan.tick(at: at(100))
        #expect(plan.waitingCount == 1 + step.sends.count)
        let before = plan.waitingCount
        // Its answer to the first request still counts, and it had no request under way
        // unless the retry just went out.
        #expect(plan.receive(from: hosts[0], sequence: 0, at: at(105)) != nil)
        #expect(plan.waitingCount == before - step.sends.count(where: { $0.address == hosts[0] }))
        #expect(plan.waitingCount >= 0)
    }

    @Test("the smallest limit is one, also when zero or less is asked for")
    func floor() {
        var plan = PingPlan(hosts: hosts, timeout: .seconds(1), retries: 0, sendsPerTick: 10, maximumWaiting: 0)
        #expect(plan.tick(at: at(0)).sends.count == 1)
    }

    @Test("without a limit the plan behaves as before")
    func unlimited() {
        var plan = PingPlan(hosts: hosts, timeout: .seconds(1), retries: 0, sendsPerTick: 10)
        #expect(plan.tick(at: at(0)).sends.count == 6)
    }

    @Test("the default of the scan options holds nothing back at the default rate and timeout")
    func defaultOption() {
        let options = ScanOptions()
        let seconds = Double(options.pingTimeout.components.seconds)
        #expect(Double(options.pingsPerSecond) * seconds <= Double(options.concurrentPings))
        #expect(options.usesPing)
        #expect(options.usesARP)
        #expect(!options.resolvesNetBIOS)
    }
}

@Suite("A scan with methods switched off")
struct ScanMethodTests {
    @Test("without ping nothing is pinged, and the ARP table finds the devices")
    func withoutPing() async throws {
        let network = try Home.network()
        var options = FakeNetwork.quickOptions
        options.usesPing = false
        let scanner = network.scanner
        let report = await collect(scanner.scan(try #require(Home.subnet), options: options))
        let summary = try #require(report.summary)
        #expect(!summary.usedPing)
        #expect(summary.usedARP)
        #expect(network.socket?.sent.isEmpty == true)
        #expect(Set(report.devices.keys) == [Home.gateway, Home.mac, Home.nas, Home.tv])
        #expect(report.devices.values.allSatisfy { $0.roundTripTime == nil })
    }

    @Test("without ARP the table is neither read nor filled, and ping finds the devices")
    func withoutARP() async throws {
        let network = try Home.network()
        var options = FakeNetwork.quickOptions
        options.usesARP = false
        let scanner = network.scanner
        let report = await collect(scanner.scan(try #require(Home.subnet), options: options))
        let summary = try #require(report.summary)
        #expect(summary.usedPing)
        #expect(!summary.usedARP)
        #expect(network.neighbours.reads == 0)
        #expect(network.neighbours.solicited.isEmpty)
        // The television only stands in the ARP table, so it is not found now.
        #expect(Set(report.devices.keys) == [Home.gateway, Home.mac, Home.nas])
        #expect(report.devices[Home.nas]?.mac == nil)
    }

    @Test("with ping and ARP off, the scan runs on what Bonjour announces")
    func bonjourAlone() async throws {
        let network = try Home.network()
        var options = FakeNetwork.quickOptions
        options.usesPing = false
        options.usesARP = false
        options.bonjourListenTime = .milliseconds(60)
        let scanner = network.scanner
        let report = await collect(scanner.scan(try #require(Home.subnet), options: options))
        let summary = try #require(report.summary)
        #expect(!summary.usedPing)
        #expect(!summary.usedARP)
        #expect(network.socket?.sent.isEmpty == true)
        #expect(network.neighbours.reads == 0)
        #expect(network.neighbours.solicited.isEmpty)
        // This Mac, and everything in the subnet that announces a service: also the address
        // no ping or ARP entry ever vouched for. The one on another network stays out.
        let ghost = IPv4Address(10, 0, 0, 13)
        #expect(Set(report.devices.keys) == [Home.mac, Home.nas, Home.tv, ghost])
        #expect(report.devices[Home.tv]?.services == [Home.airplay])
        #expect(summary.devicesFound == 4)
        #expect(report.progress.last?.done == 14)
        #expect(network.bonjour.isClosed)
    }

    @Test("with everything off there is nothing to scan with")
    func nothing() async throws {
        let network = try Home.network()
        var options = FakeNetwork.quickOptions
        options.usesPing = false
        options.usesARP = false
        options.browsesBonjour = false
        let scanner = network.scanner
        let report = await collect(scanner.scan(try #require(Home.subnet), options: options))
        #expect(report.events.count == 1)
        #expect(report.failure == .discoveryUnavailable)
        #expect(network.bonjour.browseCount == 0)
    }

    @Test("ARP off and no ping socket fails, even with Bonjour on: Bonjour alone is a choice, not a fallback")
    func noSilentFallback() async throws {
        var network = try Home.network()
        network.socket = nil
        var options = FakeNetwork.quickOptions
        options.usesARP = false
        let scanner = network.scanner
        let report = await collect(scanner.scan(try #require(Home.subnet), options: options))
        #expect(report.failure == .discoveryUnavailable)
    }

    @Test("a scan with a small limit on waiting pings still finds everything")
    func fewPingsAtATime() async throws {
        let network = try Home.network()
        var options = FakeNetwork.quickOptions
        options.concurrentPings = 2
        let scanner = network.scanner
        let report = await collect(scanner.scan(try #require(Home.subnet), options: options))
        #expect(report.summary?.devicesFound == 4)
        #expect(report.progress.last?.done == 14)
    }
}

@Suite("NetBIOS names in a scan")
struct ScanNetBIOSTests {
    static let names = [Home.gateway: "ROUTER", Home.nas: "NASBOX", Home.tv: "TV"]

    @Test("off by default: nobody is asked")
    func off() async throws {
        var network = try Home.network()
        network.netBIOS = FakeNetBIOS(names: Self.names)
        let scanner = network.scanner
        let report = await collect(scanner.scan(try #require(Home.subnet), options: FakeNetwork.quickOptions))
        #expect(network.netBIOS.asked.isEmpty)
        #expect(report.devices[Home.gateway]?.hostname == nil)
    }

    @Test("on, a device without a name gets its NetBIOS name, and a device with one keeps it")
    func on() async throws {
        var network = try Home.network()
        network.netBIOS = FakeNetBIOS(names: Self.names)
        var options = FakeNetwork.quickOptions
        options.resolvesNetBIOS = true
        let scanner = network.scanner
        let report = await collect(scanner.scan(try #require(Home.subnet), options: options))
        #expect(report.devices[Home.gateway]?.hostname == "ROUTER")
        // Reverse DNS knows the NAS, so NetBIOS is not even asked about it.
        #expect(report.devices[Home.nas]?.hostname == "nas.lan")
        #expect(!network.netBIOS.asked.contains(Home.nas))
        #expect(network.netBIOS.asked.contains(Home.gateway))
        #expect(network.netBIOS.inFlight.peak <= options.concurrentHostnameLookups)
        #expect(network.netBIOS.inFlight.now == 0)
    }

    @Test("it also works with reverse DNS switched off")
    func withoutReverseDNS() async throws {
        var network = try Home.network()
        network.netBIOS = FakeNetBIOS(names: Self.names)
        var options = FakeNetwork.quickOptions
        options.resolvesHostnames = false
        options.resolvesNetBIOS = true
        let scanner = network.scanner
        let report = await collect(scanner.scan(try #require(Home.subnet), options: options))
        #expect(network.hostnames.inFlight.total == 0)
        #expect(report.devices[Home.gateway]?.hostname == "ROUTER")
    }

    @Test("a NetBIOS name never replaces a name that is already there")
    func ledger() {
        var ledger = DeviceLedger(context: DeviceLedger.Context(vendors: NoVendors(), gateways: [], updateInterval: .zero))
        let now = ContinuousClock.now
        _ = ledger.record(.pingReply(roundTrip: .milliseconds(1)), for: Home.nas, at: now, date: .now)
        _ = ledger.record(.netBIOSName("NASBOX"), for: Home.nas, at: now, date: .now)
        #expect(ledger.devices[Home.nas]?.hostname == "NASBOX")
        _ = ledger.record(.netBIOSName("OTHER"), for: Home.nas, at: now, date: .now)
        #expect(ledger.devices[Home.nas]?.hostname == "NASBOX")
        _ = ledger.record(.hostname("nas.lan"), for: Home.nas, at: now, date: .now)
        #expect(ledger.devices[Home.nas]?.hostname == "nas.lan")
        // A name alone does not make a device.
        #expect(ledger.record(.netBIOSName("GHOST"), for: Home.tv, at: now, date: .now) == nil)
        #expect(ledger.devices[Home.tv] == nil)
    }
}
