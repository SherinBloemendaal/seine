import Testing
@testable import SeineKit

@Suite("Choosing ports")
struct PortSelectionTests {
    @Test("what people type is read as a range or a list", arguments: [
        ("1-1024", PortSelection.range(1...1024)),
        ("22,80,443", .list([22, 80, 443])),
        ("20-25, 80", .list([20, 21, 22, 23, 24, 25, 80])),
        ("443", .list([443])),
        ("  8080  ", .list([8080])),
        (" 1 - 3 ", .range(1...3)),
        ("80,22,80,21-23", .list([21, 22, 23, 80])),
        ("5-5", .list([5])),
        ("1-65535", .range(1...65_535)),
        ("0080", .list([80])),
        ("1-2,\t4", .list([1, 2, 4])),
    ])
    func accepted(text: String, selection: PortSelection) throws {
        #expect(try PortSelection(text) == selection)
    }

    @Test("what is not a list of ports fails with the reason", arguments: [
        ("", PortSelectionError.empty),
        ("   ", .empty),
        ("ssh", .invalidPort("ssh")),
        ("0", .invalidPort("0")),
        ("65536", .invalidPort("65536")),
        ("22,", .invalidPort("")),
        ("22,,80", .invalidPort("")),
        ("-80", .invalidPort("-80")),
        ("80-", .invalidPort("80-")),
        ("1-70000", .invalidPort("1-70000")),
        ("22, +80", .invalidPort("+80")),
        ("1 2", .invalidPort("1 2")),
        ("100000", .invalidPort("100000")),
        ("80-22", .invalidRange("80-22")),
        ("1-2-3", .invalidRange("1-2-3")),
        ("22, 9-5", .invalidRange("9-5")),
    ])
    func refused(text: String, error: PortSelectionError) {
        #expect(throws: error) { try PortSelection(text) }
    }

    @Test("the ports of a selection, each once and never port 0")
    func ports() {
        #expect(PortSelection.common.ports == PortService.common.map(\.port))
        #expect(PortSelection.range(0...3).ports == [1, 2, 3])
        #expect(PortSelection.range(65_534...65_535).ports == [65_534, 65_535])
        #expect(PortSelection.list([443, 0, 22, 443]).ports == [443, 22])
        #expect(PortSelection.list([]).ports.isEmpty)
        #expect(PortSelection.range(1...65_535).ports.count == 65_535)
    }
}

@Suite("Port names")
struct PortNameTests {
    @Test("ports beyond the common list have their usual names", arguments: [
        (88, "kerberos"), (389, "ldap"), (993, "imaps"), (1433, "mssql"), (2049, "nfs"), (3306, "mysql"),
        (5432, "postgresql"), (6379, "redis"), (8123, "home-assistant"), (27_017, "mongodb"), (51_820, "wireguard"),
    ])
    func wellKnown(port: Int, name: String) {
        #expect(PortService(port: UInt16(port)).name == name)
    }

    @Test("the table adds to the common list and changes nothing in it")
    func shape() {
        #expect((60...110).contains(PortService.wellKnown.count))
        #expect(PortService.wellKnown.values.allSatisfy { !$0.isEmpty && $0 == $0.lowercased() })
        for service in PortService.common {
            #expect(PortService.wellKnown[service.port] == nil)
            #expect(PortService(port: service.port) == service)
        }
        #expect(PortService.names.count == PortService.wellKnown.count + Set(PortService.common.map(\.port)).count)
        #expect(PortService(port: 12_345).name.isEmpty)
    }
}

@Suite("A port scan of one device")
struct PortScannerTests {
    let target = IPv4Address(10, 0, 0, 7)

    /// Options under which every step is reported.
    var everyStep: PortScanOptions {
        PortScanOptions(timeout: .milliseconds(200), concurrency: 8, progressInterval: .zero)
    }

    @Test("reports the start, every open port, every step and the result")
    func scan() async {
        let ports = FakePorts(open: [target: [22, 80, 97], IPv4Address(10, 0, 0, 8): [23]])
        let events = await all(PortScanner(prober: ports).scan(target, ports: .range(1...100), options: everyStep))

        #expect(events.first == .started(total: 100))
        let progress = events.compactMap { if case let .progress(done, total) = $0 { [done, total] } else { nil } }
        #expect(progress == (1...100).map { [$0, 100] })
        let open = events.compactMap { if case let .open(service) = $0 { service } else { nil } }
        #expect(Set(open) == [PortService(port: 22, name: "ssh"), PortService(port: 80, name: "http"), PortService(port: 97, name: "")])
        guard case let .finished(found, scanned, duration) = events.last else {
            Issue.record("the last event is \(String(describing: events.last))")
            return
        }
        #expect(found.map(\.port) == [22, 80, 97])
        #expect(scanned == 100)
        #expect(duration > .zero && duration < .seconds(1))
        // The start, a hundred steps, three open ports and the result.
        #expect(events.count == 105)
        #expect(ports.inFlight.total == 100)
    }

    @Test("an open port is reported before the step that counts it")
    func order() async {
        let ports = FakePorts(open: [target: [443]])
        let events = await all(PortScanner(prober: ports).scan(target, ports: .list([443]), options: everyStep))
        #expect(events.prefix(3) == [.started(total: 1), .open(PortService(port: 443, name: "https")), .progress(done: 1, total: 1)])
    }

    @Test("never more connections at once than the options allow", arguments: [1, 4])
    func bounded(concurrency: Int) async {
        let ports = FakePorts(delay: .milliseconds(3))
        var options = everyStep
        options.concurrency = concurrency
        let events = await all(PortScanner(prober: ports).scan(target, ports: .range(1...24), options: options))
        #expect(ports.inFlight.peak <= concurrency)
        #expect(ports.inFlight.peak >= 1)
        #expect(ports.inFlight.now == 0)
        guard case .finished(open: [], scanned: 24, _) = events.last else {
            Issue.record("the last event is \(String(describing: events.last))")
            return
        }
    }

    @Test("steps are thinned out, but the last one always arrives")
    func thinned() async {
        let ports = FakePorts(open: [target: [1000]])
        let options = PortScanOptions(timeout: .milliseconds(200), concurrency: 64, progressInterval: .seconds(30))
        let events = await all(PortScanner(prober: ports).scan(target, ports: .range(1...2000), options: options))
        let progress = events.compactMap { if case let .progress(done, _) = $0 { done } else { nil } }
        // The first step and the last; nothing in between within half a minute.
        #expect(progress == [1, 2000])
        #expect(events.contains(.open(PortService(port: 1000, name: ""))))
    }

    @Test("nothing to scan finishes at once")
    func empty() async {
        let events = await all(PortScanner(prober: FakePorts()).scan(target, ports: .list([]), options: everyStep))
        #expect(events.count == 2)
        #expect(events.first == .started(total: 0))
        guard case .finished(open: [], scanned: 0, _) = events.last else {
            Issue.record("the last event is \(String(describing: events.last))")
            return
        }
    }

    @Test("stopping the reader ends every connection that is being tried")
    func stopped() async {
        let ports = FakePorts(delay: .seconds(60))
        var options = everyStep
        options.timeout = .seconds(60)
        for await event in PortScanner(prober: ports).scan(target, ports: .range(1...1000), options: options) {
            #expect(event == .started(total: 1000))
            break
        }
        #expect(await eventually { ports.inFlight.now == 0 })
        // Far fewer than all ports were ever started.
        #expect(ports.inFlight.total <= 16)
    }

    @Test("cancelling the reading task ends the scan without a result")
    func cancelled() async {
        let ports = FakePorts(delay: .seconds(60))
        let stream = PortScanner(prober: ports).scan(target, ports: .common, options: PortScanOptions(timeout: .seconds(60)))
        let reading = Task { await all(stream) }
        #expect(await eventually { ports.inFlight.now > 0 })
        reading.cancel()
        let events = await reading.value
        #expect(events == [.started(total: PortService.common.count)])
        #expect(await eventually { ports.inFlight.now == 0 })
    }
}
