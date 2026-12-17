import Testing
@testable import SeineKit

@Suite("DNS names on the wire")
struct DNSWireTests {
    @Test("a plain name, the root, and where each ends")
    func plain() throws {
        let message = wireName("www.example.com") + [0xAA]
        let found = try #require(DNSWire.name(in: message, at: 0))
        #expect(found.name == "www.example.com")
        #expect(found.end == 17)
        let root = try #require(DNSWire.name(in: [0, 9], at: 0))
        #expect(root.name == ".")
        #expect(root.end == 1)
        // Starting in the middle reads the rest.
        #expect(DNSWire.name(in: message, at: 4)?.name == "example.com")
    }

    @Test("a pointer continues the name earlier in the message")
    func compressed() throws {
        // Offset 0: example.com. Offset 13: www, then a pointer to 0. Offset 19: a bare pointer to 13.
        let message = wireName("example.com") + [3] + Array("www".utf8) + [0xC0, 0] + [0xC0, 13] + [0xEE]
        let first = try #require(DNSWire.name(in: message, at: 13))
        #expect(first.name == "www.example.com")
        // The end is where the name was written, not where it pointed to.
        #expect(first.end == 19)
        let second = try #require(DNSWire.name(in: message, at: 19))
        #expect(second.name == "www.example.com")
        #expect(second.end == 21)
    }

    @Test("pointers that could loop, or lead nowhere, are refused")
    func hostile() {
        // To itself.
        #expect(DNSWire.name(in: [0xC0, 0], at: 0) == nil)
        // Forward.
        #expect(DNSWire.name(in: [0xC0, 2, 0], at: 0) == nil)
        // Two that point at each other.
        #expect(DNSWire.name(in: [0xC0, 2, 0xC0, 0], at: 0) == nil)
        #expect(DNSWire.name(in: [0xC0, 2, 0xC0, 0], at: 2) == nil)
        // Back to a label that runs on into the same pointer.
        #expect(DNSWire.name(in: [1, 0x61, 0xC0, 0], at: 2) == nil)
        #expect(DNSWire.name(in: [1, 0x61, 0xC0, 0], at: 0) == nil)
        // Outside the message, cut off, and the two label kinds that do not exist.
        #expect(DNSWire.name(in: [0xC1, 0xFF], at: 0) == nil)
        #expect(DNSWire.name(in: [0xC0], at: 0) == nil)
        #expect(DNSWire.name(in: [0x40, 0], at: 0) == nil)
        #expect(DNSWire.name(in: [0x80, 0], at: 0) == nil)
        #expect(DNSWire.name(in: [5, 0x61, 0x62], at: 0) == nil)
        #expect(DNSWire.name(in: [3, 0x61, 0x62, 0x63], at: 0) == nil)
        #expect(DNSWire.name(in: [], at: 0) == nil)
        #expect(DNSWire.name(in: [0], at: 1) == nil)
        #expect(DNSWire.name(in: [0], at: -1) == nil)
    }

    @Test("a name longer than 255 bytes is refused, one of exactly 255 is read")
    func length() {
        // Four labels of 63, 63, 63 and 61 bytes: 4 + 250 + 1 = 255 on the wire.
        func labels(_ lengths: [Int]) -> [UInt8] {
            lengths.flatMap { (length: Int) -> [UInt8] in [UInt8(length)] + [UInt8](repeating: 0x61, count: length) } + [0]
        }
        let longest = labels([63, 63, 63, 61])
        #expect(longest.count == 255)
        #expect(DNSWire.name(in: longest, at: 0)?.name.utf8.count == 253)
        let tooLong = labels([63, 63, 63, 62])
        #expect(DNSWire.name(in: tooLong, at: 0) == nil)
        // A chain of pointers that each add a label: long, but it ends.
        var chain: [UInt8] = [0]
        for _ in 0..<200 {
            let previous = chain.count - (chain.count == 1 ? 1 : 4)
            chain += [1, 0x61, 0xC0 | UInt8(previous >> 8), UInt8(previous & 0xFF)]
        }
        #expect(DNSWire.name(in: chain, at: chain.count - 4) == nil)
        #expect(DNSWire.name(in: chain, at: 1 + 4 * 99)?.name.split(separator: ".").count == 100)
    }

    @Test("odd bytes in a label stay readable and cannot be taken for a dot")
    func escaping() {
        #expect(DNSWire.text(of: Array("a.b".utf8)) == "a\\.b")
        #expect(DNSWire.text(of: Array("a\\b".utf8)) == "a\\\\b")
        #expect(DNSWire.text(of: Array("Living Room".utf8)) == "Living Room")
        #expect(DNSWire.text(of: Array("café".utf8)) == "café")
        #expect(DNSWire.text(of: [0x61, 0x00, 0x07]) == "a\\000\\007")
        // Not UTF-8: every high byte as a number.
        #expect(DNSWire.text(of: [0x61, 0xFF, 0x2E]) == "a\\255\\.")
        #expect(DNSWire.name(in: [3, 0x61, 0x2E, 0x62, 1, 0x63, 0], at: 0)?.name == "a\\.b.c")
    }
}

@Suite("DNS record data")
struct DNSRecordDataTests {
    typealias Parsed = DNSRecordData.Parsed

    @Test("addresses")
    func addresses() {
        #expect(DNSRecordData.parse(type: .a, data: [93, 184, 216, 34]) == Parsed(value: "93.184.216.34"))
        let v6: [UInt8] = [0x26, 0x06, 0x28, 0x00, 0x02, 0x20, 0x00, 0x01, 0x02, 0x48, 0x18, 0x93, 0x25, 0xC8, 0x19, 0x46]
        #expect(DNSRecordData.parse(type: .aaaa, data: v6) == Parsed(value: "2606:2800:220:1:248:1893:25c8:1946"))
        #expect(DNSRecordData.parse(type: .aaaa, data: [UInt8](repeating: 0, count: 15) + [1]) == Parsed(value: "::1"))
        #expect(DNSRecordData.parse(type: .a, data: [1, 2, 3]) == nil)
        #expect(DNSRecordData.parse(type: .a, data: [1, 2, 3, 4, 5]) == nil)
        #expect(DNSRecordData.parse(type: .aaaa, data: [1, 2, 3, 4]) == nil)
    }

    @Test("records that hold one name", arguments: [DNSRecordType.cname, .ns, .ptr])
    func names(type: DNSRecordType) {
        #expect(DNSRecordData.parse(type: type, data: wireName("host.example.com")) == Parsed(value: "host.example.com"))
        // Bytes after the name, or a name that is cut off.
        #expect(DNSRecordData.parse(type: type, data: wireName("host.example.com") + [0]) == nil)
        #expect(DNSRecordData.parse(type: type, data: Array(wireName("host.example.com").dropLast())) == nil)
        #expect(DNSRecordData.parse(type: type, data: []) == nil)
    }

    @Test("MX: the preference and the mail server")
    func mx() {
        #expect(DNSRecordData.parse(type: .mx, data: [0, 10] + wireName("mail.example.com")) == Parsed(value: "mail.example.com", priority: 10))
        #expect(DNSRecordData.parse(type: .mx, data: [0x01, 0x00, 0]) == Parsed(value: ".", priority: 256))
        #expect(DNSRecordData.parse(type: .mx, data: [0, 10]) == nil)
        #expect(DNSRecordData.parse(type: .mx, data: [0]) == nil)
    }

    @Test("SRV: priority, then weight, port and host")
    func srv() {
        let data: [UInt8] = [0, 5, 0, 20, 0x1F, 0x90] + wireName("sip.example.com")
        #expect(DNSRecordData.parse(type: .srv, data: data) == Parsed(value: "20 8080 sip.example.com", priority: 5))
        #expect(DNSRecordData.parse(type: .srv, data: Array(data.prefix(6))) == nil)
        #expect(DNSRecordData.parse(type: .srv, data: Array(data.dropLast(2))) == nil)
    }

    @Test("SOA: two names and five numbers")
    func soa() {
        let numbers: [UInt8] = [0x78, 0x5F, 0x3C, 0x1A, 0, 0, 0x1C, 0x20, 0, 0, 0x0E, 0x10, 0, 0x12, 0x75, 0, 0, 0, 0x0E, 0x10]
        let data = wireName("ns.example.com") + wireName("admin.example.com") + numbers
        #expect(DNSRecordData.parse(type: .soa, data: data) == Parsed(value: "ns.example.com admin.example.com 2019507226 7200 3600 1209600 3600"))
        #expect(DNSRecordData.parse(type: .soa, data: Array(data.dropLast())) == nil)
        #expect(DNSRecordData.parse(type: .soa, data: data + [0]) == nil)
        #expect(DNSRecordData.parse(type: .soa, data: wireName("ns.example.com")) == nil)
    }

    @Test("TXT: every string between quotes")
    func txt() {
        func string(_ text: String) -> [UInt8] { [UInt8(text.utf8.count)] + Array(text.utf8) }
        #expect(DNSRecordData.parse(type: .txt, data: string("v=spf1 -all")) == Parsed(value: "\"v=spf1 -all\""))
        #expect(DNSRecordData.parse(type: .txt, data: string("a") + string("") + string("say \"hi\" \\")) == Parsed(value: "\"a\" \"\" \"say \\\"hi\\\" \\\\\""))
        #expect(DNSRecordData.parse(type: .txt, data: [0]) == Parsed(value: "\"\""))
        // A string that claims more bytes than there are, and no string at all.
        #expect(DNSRecordData.parse(type: .txt, data: [5, 0x61]) == nil)
        #expect(DNSRecordData.parse(type: .txt, data: []) == nil)
        // Bytes that are not text do not crash it.
        #expect(DNSRecordData.parse(type: .txt, data: [2, 0xFF, 0xFE]) != nil)
    }

    @Test("inside a whole message, a name may point back into it, but not out of its record")
    func insideMessage() {
        // Offset 0: example.com (13 bytes). Offset 13: an MX record's data: preference, "mail", pointer to 0.
        let message = wireName("example.com") + [0, 20, 4] + Array("mail".utf8) + [0xC0, 0] + [7, 7]
        #expect(DNSRecordData.parse(type: .mx, in: message, at: 13..<22) == Parsed(value: "mail.example.com", priority: 20))
        // The same data standing alone has no message to point into. Refused, not followed.
        #expect(DNSRecordData.parse(type: .mx, data: Array(message[13..<22])) == nil)
        // A record that claims to be shorter than the name in it.
        #expect(DNSRecordData.parse(type: .mx, in: message, at: 13..<20) == nil)
        // A range outside the message.
        #expect(DNSRecordData.parse(type: .mx, in: message, at: 13..<99) == nil)
        #expect(DNSRecordData.parse(type: .a, in: message, at: 22..<26) == nil)
    }

    @Test("noise never crashes or hangs it, whatever the type")
    func noise() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<3000 {
            let bytes: [UInt8] = (0..<Int.random(in: 0...64, using: &generator)).map { _ in
                // Many pointer bytes and small lengths, so the deeper paths are reached.
                let likely: [UInt8] = [0xC0, 0, 1, 2, 3, UInt8.random(in: .min ... .max, using: &generator)]
                return likely[Int.random(in: 0..<likely.count, using: &generator)]
            }
            for type in DNSRecordType.allCases {
                _ = DNSRecordData.parse(type: type, data: bytes)
                let start = Int.random(in: 0...bytes.count, using: &generator)
                _ = DNSRecordData.parse(type: type, in: bytes, at: start..<bytes.count)
            }
            for offset in 0...bytes.count { _ = DNSWire.name(in: bytes, at: offset) }
        }
    }
}

@Suite("A DNS lookup")
struct DNSLookupTests {
    typealias Question = FakeDNS.Question

    func lookup(_ dns: FakeDNS, servers: [String] = ["10.0.0.1", "9.9.9.9"]) -> DNSLookup {
        DNSLookup(resolver: dns, configuration: FakeDNSConfiguration(configuration: DNSConfiguration(servers: servers, searchDomains: ["lan"])))
    }

    @Test("the reverse name of an address")
    func reverseName() {
        #expect(DNSLookup.reverseName(for: IPv4Address(192, 168, 1, 10)) == "10.1.168.192.in-addr.arpa")
        #expect(DNSLookup.reverseName(for: IPv4Address(8, 8, 4, 4)) == "4.4.8.8.in-addr.arpa")
        #expect(DNSLookup.reverseName(for: IPv4Address(0, 0, 0, 0)) == "0.0.0.0.in-addr.arpa")
    }

    @Test("the name a question is asked for", arguments: [
        ("example.com", DNSRecordType.a, "example.com"),
        ("  example.com.  ", .aaaa, "example.com"),
        ("192.168.1.10", .ptr, "10.1.168.192.in-addr.arpa"),
        (" 8.8.8.8 ", .ptr, "8.8.8.8.in-addr.arpa"),
        ("10.1.168.192.in-addr.arpa", .ptr, "10.1.168.192.in-addr.arpa"),
        // Only a PTR question turns an address around.
        ("192.168.1.10", .a, "192.168.1.10"),
        ("_sip._tcp.example.com", .srv, "_sip._tcp.example.com"),
        ("münchen.de", .a, "münchen.de"),
        ("localhost", .a, "localhost"),
    ])
    func questionName(text: String, type: DNSRecordType, name: String) throws {
        #expect(try DNSLookup.questionName(text, type: type) == name)
    }

    @Test("what cannot be a DNS name is refused before anything is asked", arguments: [
        "", "   ", ".", "..", "a..b", ".example.com", "exa mple.com", "tab\there",
        String(repeating: "a", count: 64) + ".com",
        Array(repeating: String(repeating: "a", count: 50), count: 5).joined(separator: "."),
    ])
    func invalid(text: String) async {
        let dns = FakeDNS()
        await #expect(throws: DNSError.invalidName) { try await lookup(dns).query(text, type: .a, timeout: .seconds(1)) }
        #expect(dns.asked.isEmpty)
    }

    @Test("an answer with the aliases that lead to it, in the resolver's order")
    func aliases() async throws {
        let dns = FakeDNS([Question(name: "www.example.com", type: 1): [
            DNSRawRecord(name: "www.example.com", type: 5, ttl: 300, data: wireName("edge.example.net")),
            DNSRawRecord(name: "edge.example.net", type: 1, ttl: 60, data: [93, 184, 216, 34]),
            DNSRawRecord(name: "edge.example.net", type: 1, ttl: 60, data: [93, 184, 216, 35]),
            // The same record twice, one that is damaged, and one of a type this does not read.
            DNSRawRecord(name: "edge.example.net", type: 1, ttl: 60, data: [93, 184, 216, 34]),
            DNSRawRecord(name: "edge.example.net", type: 1, ttl: 60, data: [93, 184]),
            DNSRawRecord(name: "edge.example.net", type: 46, ttl: 60, data: [1, 2, 3]),
        ]])
        let answer = try await lookup(dns).query("www.example.com.", type: .a, timeout: .seconds(1))
        #expect(answer.records == [
            DNSRecord(name: "www.example.com", type: .cname, ttl: 300, value: "edge.example.net"),
            DNSRecord(name: "edge.example.net", type: .a, ttl: 60, value: "93.184.216.34"),
            DNSRecord(name: "edge.example.net", type: .a, ttl: 60, value: "93.184.216.35"),
        ])
        #expect(answer.resolver == "10.0.0.1")
        #expect(answer.duration >= .zero && answer.duration < .seconds(1))
        #expect(dns.asked == [Question(name: "www.example.com", type: 1)])
    }

    @Test("mail servers come with their preference")
    func mailServers() async throws {
        let dns = FakeDNS([Question(name: "example.com", type: 15): [
            DNSRawRecord(name: "example.com", type: 15, ttl: 3600, data: [0, 20] + wireName("backup.example.com")),
            DNSRawRecord(name: "example.com", type: 15, ttl: 3600, data: [0, 10] + wireName("mail.example.com")),
        ]])
        let answer = try await lookup(dns).query("example.com", type: .mx)
        #expect(answer.records.map(\.priority) == [20, 10])
        #expect(answer.records.map(\.value) == ["backup.example.com", "mail.example.com"])
        #expect(answer.records.allSatisfy { $0.type == .mx && $0.ttl == 3600 })
    }

    @Test("a PTR question for an address asks for its reverse name")
    func reverse() async throws {
        let dns = FakeDNS([Question(name: "10.1.168.192.in-addr.arpa", type: 12): [
            DNSRawRecord(name: "10.1.168.192.in-addr.arpa", type: 12, ttl: 0, data: wireName("printer.lan")),
        ]])
        let answer = try await lookup(dns).query("192.168.1.10", type: .ptr)
        #expect(answer.records == [DNSRecord(name: "10.1.168.192.in-addr.arpa", type: .ptr, ttl: 0, value: "printer.lan")])
    }

    @Test("every type can be asked for under its own number", arguments: [
        (DNSRecordType.a, 1, "A"), (.ns, 2, "NS"), (.cname, 5, "CNAME"), (.soa, 6, "SOA"), (.ptr, 12, "PTR"),
        (.mx, 15, "MX"), (.txt, 16, "TXT"), (.aaaa, 28, "AAAA"), (.srv, 33, "SRV"),
    ])
    func types(type: DNSRecordType, number: Int, name: String) async {
        #expect(type.rawValue == UInt16(number))
        #expect(type.description == name)
        let dns = FakeDNS()
        await #expect(throws: DNSError.notFound) { try await lookup(dns).query("example.com", type: type) }
        #expect(dns.asked == [Question(name: "example.com", type: UInt16(number))])
    }

    @Test("no record of the type asked for is not found, also when aliases came back")
    func nothingUseful() async {
        let dns = FakeDNS([
            Question(name: "alias.example.com", type: 28): [DNSRawRecord(name: "alias.example.com", type: 5, ttl: 60, data: wireName("v4only.example.com"))],
            Question(name: "damaged.example.com", type: 1): [DNSRawRecord(name: "damaged.example.com", type: 1, ttl: 60, data: [1])],
            Question(name: "empty.example.com", type: 1): [],
        ])
        await #expect(throws: DNSError.notFound) { try await lookup(dns).query("alias.example.com", type: .aaaa) }
        await #expect(throws: DNSError.notFound) { try await lookup(dns).query("damaged.example.com", type: .a) }
        await #expect(throws: DNSError.notFound) { try await lookup(dns).query("empty.example.com", type: .a) }
    }

    @Test("what the resolver reports is passed on", arguments: [DNSError.notFound, .timeout, .failed(code: -65_563)])
    func failures(error: DNSError) async {
        await #expect(throws: error) { try await lookup(FakeDNS(failure: error)).query("example.com", type: .a) }
    }

    @Test("a slow resolver is given up on after the timeout")
    func timeout() async {
        let started = ContinuousClock.now
        await #expect(throws: DNSError.timeout) {
            try await lookup(FakeDNS(delay: .seconds(60))).query("example.com", type: .a, timeout: .milliseconds(30))
        }
        // Far under the resolver's minute, with room for a machine that is busy with other tests.
        #expect(started.duration(to: .now) < .seconds(20))
    }

    @Test("cancelling the task ends the lookup at once")
    func cancelled() async {
        let dns = FakeDNS(delay: .seconds(60))
        let slow = lookup(dns)
        let asking = Task { () async -> DNSError? in
            do throws(DNSError) {
                _ = try await slow.query("example.com", type: .a, timeout: .seconds(60))
                return nil
            } catch {
                return error
            }
        }
        #expect(await eventually { !dns.asked.isEmpty })
        let cancelled = ContinuousClock.now
        asking.cancel()
        #expect(await asking.value == .cancelled)
        #expect(cancelled.duration(to: .now) < .seconds(1))
    }

    @Test("the resolver is the first configured server, and unknown for local names or without servers")
    func resolver() async throws {
        let records = [DNSRawRecord(name: "x", type: 1, ttl: 1, data: [10, 0, 0, 9])]
        let dns = FakeDNS([
            Question(name: "nas.lan", type: 1): records,
            Question(name: "Printer.local", type: 1): records,
        ])
        #expect(try await lookup(dns).query("nas.lan", type: .a).resolver == "10.0.0.1")
        #expect(try await lookup(dns).query("Printer.local.", type: .a).resolver == nil)
        #expect(try await lookup(dns, servers: []).query("nas.lan", type: .a).resolver == nil)
        #expect(DNSLookup.isLocal("local"))
        #expect(!DNSLookup.isLocal("notlocal"))
        #expect(!DNSLookup.isLocal("local.example.com"))
    }
}
