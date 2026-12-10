import Darwin
import Foundation
import Testing
@testable import SeineKit

@Suite("DNS messages on the wire")
struct DNSMessageTests {
    static let question = DNSQuestion(name: "example.com", type: 1)

    @Test("a query is the header, the name in parts, the type and the class")
    func query() throws {
        let bytes = try #require(DNSMessage.query(id: 0x1234, question: Self.question))
        // Number, "recursion desired", one question.
        #expect(Array(bytes.prefix(12)) == [0x12, 0x34, 0x01, 0x00, 0, 1, 0, 0, 0, 0, 0, 0])
        #expect(Array(bytes.dropFirst(12)) == wireName("example.com") + [0, 1, 0, 1])
        let chaos = try #require(DNSMessage.query(id: 1, question: DNSQuestion(name: "whoami.cloudflare", type: 16, recordClass: 3)))
        #expect(Array(chaos.suffix(4)) == [0, 16, 0, 3])
    }

    @Test("a name that cannot be written gives no query", arguments: [
        "", "a..b", ".example.com", "example.com.", String(repeating: "a", count: 64) + ".com",
        "m\u{FC}nchen.de", "two words.com", Array(repeating: "abcdefgh", count: 29).joined(separator: "."),
    ])
    func unwritable(name: String) {
        #expect(DNSMessage.query(id: 1, question: DNSQuestion(name: name, type: 1)) == nil)
    }

    @Test("the longest part and the longest name still fit")
    func limits() {
        #expect(DNSMessage.query(id: 1, question: DNSQuestion(name: String(repeating: "a", count: 63) + ".com", type: 1)) != nil)
        let longest = Array(repeating: String(repeating: "a", count: 49), count: 5).joined(separator: ".") + ".nl"
        #expect(longest.utf8.count == 252)
        #expect(DNSMessage.query(id: 1, question: DNSQuestion(name: longest, type: 1)) != nil)
    }

    @Test("an answer is read: header, question, and records with names that point back")
    func parse() throws {
        let query = try #require(DNSMessage.query(id: 0x1234, question: Self.question))
        let bytes = dnsReply(to: query, records: [
            WireRecord(type: 5, ttl: 300, data: [3] + Array("www".utf8) + [0xC0, 0x0C]),
            WireRecord(type: 1, ttl: 60, data: [93, 184, 216, 34], name: "www.example.com"),
        ])
        let message = try #require(DNSMessage.parse(bytes))
        #expect(message.id == 0x1234)
        #expect(message.isResponse)
        #expect(!message.isTruncated)
        #expect(message.responseCode == 0)
        #expect(message.question == Self.question)
        #expect(message.answers.map(\.name) == ["example.com", "www.example.com"])
        #expect(message.answers.map(\.ttl) == [300, 60])
        #expect(message.records(in: bytes, recordClass: 1) == [
            DNSRecord(name: "example.com", type: .cname, ttl: 300, value: "www.example.com", priority: nil),
            DNSRecord(name: "www.example.com", type: .a, ttl: 60, value: "93.184.216.34", priority: nil),
        ])
    }

    @Test("only an answer with the same number and the same question counts")
    func matching() throws {
        let query = try #require(DNSMessage.query(id: 0x1234, question: Self.question))
        let reply = try #require(DNSMessage.parse(dnsReply(to: query)))
        #expect(reply.answers(Self.question, id: 0x1234))
        #expect(!reply.answers(Self.question, id: 0x1235))
        #expect(!reply.answers(DNSQuestion(name: "example.org", type: 1), id: 0x1234))
        #expect(!reply.answers(DNSQuestion(name: "example.com", type: 28), id: 0x1234))
        #expect(!reply.answers(DNSQuestion(name: "example.com", type: 1, recordClass: 3), id: 0x1234))
        // Capitals make no difference to a DNS name.
        #expect(reply.answers(DNSQuestion(name: "Example.COM", type: 1), id: 0x1234))
        // The query itself is not an answer, and neither is an answer without a question.
        #expect(try #require(DNSMessage.parse(query)).answers(Self.question, id: 0x1234) == false)
        var bare = Array(dnsReply(to: query).prefix(12))
        bare[5] = 0
        #expect(try #require(DNSMessage.parse(bare)).answers(Self.question, id: 0x1234) == false)
    }

    @Test("records of another class, of an unknown type, damaged or double are left out")
    func records() throws {
        let query = try #require(DNSMessage.query(id: 1, question: Self.question))
        let bytes = dnsReply(to: query, records: [
            WireRecord(type: 1, data: [10, 0, 0, 1]),
            WireRecord(type: 1, data: [10, 0, 0, 1]),
            WireRecord(type: 1, recordClass: 3, data: [10, 0, 0, 2]),
            WireRecord(type: 99, data: [1, 2, 3]),
            WireRecord(type: 1, data: [10, 0, 0]),
            WireRecord(type: 1, data: [10, 0, 0, 3]),
        ])
        let message = try #require(DNSMessage.parse(bytes))
        #expect(message.answers.count == 6)
        #expect(message.records(in: bytes, recordClass: 1).map(\.value) == ["10.0.0.1", "10.0.0.3"])
        #expect(message.records(in: bytes, recordClass: 3).map(\.value) == ["10.0.0.2"])
    }

    @Test("a message cut off anywhere is refused, unless it says itself that it was cut off")
    func cutOff() throws {
        let query = try #require(DNSMessage.query(id: 1, question: Self.question))
        let records = [WireRecord(type: 1, data: [10, 0, 0, 1]), WireRecord(type: 1, data: [10, 0, 0, 2])]
        let whole = dnsReply(to: query, records: records)
        for length in 0..<whole.count {
            #expect(DNSMessage.parse(Array(whole.prefix(length))) == nil, "cut at \(length)")
        }
        let truncated = dnsReply(to: query, records: records, isTruncated: true)
        let firstOnly = try #require(DNSMessage.parse(Array(truncated.dropLast(5))))
        #expect(firstOnly.isTruncated)
        #expect(firstOnly.answers.count == 1)
        // The question has to be whole even then.
        #expect(DNSMessage.parse(Array(truncated.prefix(20))) == nil)
    }

    @Test("counts that claim more than there is, and names that point in circles, end without a crash")
    func hostile() {
        #expect(DNSMessage.parse([0, 1, 0x81, 0x80, 0xFF, 0xFF, 0xFF, 0xFF, 0, 0, 0, 0]) == nil)
        #expect(DNSMessage.parse([0, 1, 0x81, 0x80, 0, 0, 0xFF, 0xFF, 0, 0, 0, 0]) == nil)
        // A name that points at itself.
        #expect(DNSMessage.parse([0, 1, 0x81, 0x80, 0, 1, 0, 0, 0, 0, 0, 0, 0xC0, 0x0C, 0, 1, 0, 1]) == nil)
        #expect(DNSMessage.parse([]) == nil)
    }

    @Test("random bytes and randomly damaged answers never crash the reader")
    func noise() throws {
        var numbers = SteadyNumbers(state: 7)
        let query = try #require(DNSMessage.query(id: 1, question: Self.question))
        let whole = dnsReply(to: query, records: [
            WireRecord(type: 16, data: [5] + Array("hello".utf8)),
            WireRecord(type: 15, data: [0, 10] + wireName("mail.example.com")),
            WireRecord(type: 5, data: [0xC0, 0x0C]),
        ])
        for _ in 0..<3000 {
            let length = Int.random(in: 0...80, using: &numbers)
            let bytes = (0..<length).map { _ in UInt8.random(in: .min ... .max, using: &numbers) }
            if let message = DNSMessage.parse(bytes) { _ = message.records(in: bytes, recordClass: 1) }
            var damaged = whole
            for _ in 0..<3 {
                damaged[Int.random(in: 2..<damaged.count, using: &numbers)] = UInt8.random(in: .min ... .max, using: &numbers)
            }
            if let message = DNSMessage.parse(damaged) { _ = message.records(in: damaged, recordClass: 1) }
        }
    }
}

@Suite("A DNS lookup at a chosen server")
struct DNSServerLookupTests {
    static let server = IPv4Address(9, 9, 9, 9)
    static let address = WireRecord(type: 1, ttl: 120, data: [192, 0, 2, 7])

    func lookup(_ transport: FakeDNSTransport, system: FakeDNS = FakeDNS()) -> DNSLookup {
        DNSLookup(
            resolver: system,
            configuration: FakeDNSConfiguration(configuration: DNSConfiguration(servers: ["10.0.0.1", "8.8.8.8"], searchDomains: [])),
            client: DNSClient(transport: transport)
        )
    }

    func failure(_ work: () async throws(DNSError) -> DNSAnswer) async -> DNSError? {
        do throws(DNSError) {
            _ = try await work()
            return nil
        } catch {
            return error
        }
    }

    @Test("the question goes to that server over UDP, and the answer names it as the resolver")
    func answered() async throws {
        let transport = FakeDNSTransport { query, _ in [dnsReply(to: query, records: [Self.address])] }
        let system = FakeDNS()
        let answer = try await lookup(transport, system: system).query("seine.test", type: .a, timeout: .seconds(2), server: Self.server)
        #expect(answer.records == [DNSRecord(name: "seine.test", type: .a, ttl: 120, value: "192.0.2.7", priority: nil)])
        #expect(answer.resolver == "9.9.9.9")
        #expect(answer.duration >= .zero)
        // The resolver of the system is left alone.
        #expect(system.asked.isEmpty)
        let exchange = try #require(transport.exchanges.first)
        #expect(transport.exchanges.count == 1)
        #expect(exchange.server == Self.server)
        #expect(exchange.port == 53)
        #expect(exchange.channel == .datagram)
        #expect(exchange.timeout == .seconds(2))
        let sent = try #require(DNSMessage.parse(exchange.query))
        #expect(sent.question == DNSQuestion(name: "seine.test", type: 1))
        #expect(!sent.isResponse)
        // Recursion desired, and nothing after the question: no EDNS.
        #expect(exchange.query[2] == 0x01)
        #expect(exchange.query.count == 12 + wireName("seine.test").count + 4)
    }

    @Test("every question gets its own number")
    func numbers() async throws {
        let transport = FakeDNSTransport { query, _ in [dnsReply(to: query, records: [Self.address])] }
        let lookup = lookup(transport)
        for _ in 0..<8 { _ = try await lookup.query("seine.test", type: .a, server: Self.server) }
        let ids = Set(transport.exchanges.map { Array($0.query.prefix(2)) })
        // Eight random numbers out of 65536 that are all the same would be a fixed number.
        #expect(ids.count > 1)
    }

    @Test("without a server the system resolver is asked and the transport is not")
    func systemPath() async throws {
        let transport = FakeDNSTransport()
        let system = FakeDNS([FakeDNS.Question(name: "seine.test", type: 1): [DNSRawRecord(name: "seine.test", type: 1, ttl: 5, data: [192, 0, 2, 9])]])
        let answer = try await lookup(transport, system: system).query("seine.test", type: .a)
        #expect(answer.records.map(\.value) == ["192.0.2.9"])
        // The first configured server, as before.
        #expect(answer.resolver == "10.0.0.1")
        #expect(transport.exchanges.isEmpty)
    }

    @Test("an answer with another number or another question is passed over")
    func forged() async throws {
        let transport = FakeDNSTransport { query, _ in
            let other = DNSMessage.query(id: UInt16(query[0]) << 8 | UInt16(query[1]), question: DNSQuestion(name: "evil.test", type: 1)) ?? []
            return [
                dnsReply(to: query, records: [WireRecord(type: 1, data: [6, 6, 6, 6])], id: (UInt16(query[0]) << 8 | UInt16(query[1])) &+ 1),
                dnsReply(to: other, records: [WireRecord(type: 1, data: [6, 6, 6, 6])]),
                [0xDE, 0xAD],
                query,
                dnsReply(to: query, records: [Self.address]),
            ]
        }
        let answer = try await lookup(transport).query("seine.test", type: .a, server: Self.server)
        #expect(answer.records.map(\.value) == ["192.0.2.7"])
    }

    @Test("when only forged answers arrive, the lookup times out")
    func onlyForged() async {
        let transport = FakeDNSTransport { query, _ in
            [dnsReply(to: query, records: [WireRecord(type: 1, data: [6, 6, 6, 6])], id: (UInt16(query[0]) << 8 | UInt16(query[1])) &+ 1)]
        }
        let lookup = lookup(transport)
        #expect(await failure { () throws(DNSError) in try await lookup.query("seine.test", type: .a, server: Self.server) } == .timeout)
    }

    @Test("an answer that was cut off is asked for again over TCP, with the same question")
    func truncated() async throws {
        let transport = FakeDNSTransport { query, channel in
            switch channel {
            case .datagram: [dnsReply(to: query, isTruncated: true)]
            case .stream: [dnsReply(to: query, records: [Self.address, WireRecord(type: 1, data: [192, 0, 2, 8])])]
            }
        }
        let answer = try await lookup(transport).query("seine.test", type: .a, timeout: .seconds(2), server: Self.server)
        #expect(answer.records.map(\.value) == ["192.0.2.7", "192.0.2.8"])
        #expect(transport.exchanges.map(\.channel) == [.datagram, .stream])
        #expect(transport.exchanges[0].query == transport.exchanges[1].query)
        #expect(transport.exchanges[1].server == Self.server)
        // What is left of the timeout, never more than all of it.
        #expect(transport.exchanges[1].timeout <= .seconds(2))
        #expect(transport.exchanges[1].timeout > .zero)
    }

    @Test("an answer that is cut off over TCP too is an error, not half an answer")
    func truncatedTwice() async {
        let transport = FakeDNSTransport { query, _ in [dnsReply(to: query, records: [Self.address], isTruncated: true)] }
        let lookup = lookup(transport)
        #expect(await failure { () throws(DNSError) in try await lookup.query("seine.test", type: .a, server: Self.server) } == .failed(code: 1000 + EBADMSG))
    }

    @Test("what the server says about the name becomes the error", arguments: [
        (UInt8(3), DNSError.notFound), (UInt8(2), DNSError.failed(code: 2)), (UInt8(5), DNSError.failed(code: 5)),
    ])
    func responseCodes(code: UInt8, expected: DNSError) async {
        let transport = FakeDNSTransport { query, _ in [dnsReply(to: query, code: code)] }
        let lookup = lookup(transport)
        #expect(await failure { () throws(DNSError) in try await lookup.query("seine.test", type: .a, server: Self.server) } == expected)
    }

    @Test("an answer without a record of the type asked for means not found")
    func otherTypesOnly() async throws {
        let alias = WireRecord(type: 5, data: wireName("www.seine.test"))
        let empty = FakeDNSTransport { query, _ in [dnsReply(to: query)] }
        let aliasOnly = FakeDNSTransport { query, _ in [dnsReply(to: query, records: [alias])] }
        let emptyLookup = lookup(empty)
        let aliasLookup = lookup(aliasOnly)
        #expect(await failure { () throws(DNSError) in try await emptyLookup.query("seine.test", type: .a, server: Self.server) } == .notFound)
        #expect(await failure { () throws(DNSError) in try await aliasLookup.query("seine.test", type: .a, server: Self.server) } == .notFound)
        // With the record itself, the alias that led to it is shown too.
        let both = FakeDNSTransport { query, _ in
            [dnsReply(to: query, records: [alias, WireRecord(type: 1, data: [192, 0, 2, 7], name: "www.seine.test")])]
        }
        let answer = try await lookup(both).query("seine.test", type: .a, server: Self.server)
        #expect(answer.records.map(\.type) == [.cname, .a])
    }

    @Test("an address is asked for by its reverse name")
    func reverse() async throws {
        let transport = FakeDNSTransport { query, _ in [dnsReply(to: query, records: [WireRecord(type: 12, data: wireName("nas.lan"))])] }
        let answer = try await lookup(transport).query("192.168.1.10", type: .ptr, server: Self.server)
        #expect(answer.records.map(\.value) == ["nas.lan"])
        #expect(DNSMessage.parse(transport.exchanges[0].query)?.question?.name == "10.1.168.192.in-addr.arpa")
    }

    @Test("a name that cannot be asked is refused before anything is sent")
    func invalid() async {
        let transport = FakeDNSTransport()
        let lookup = lookup(transport)
        #expect(await failure { () throws(DNSError) in try await lookup.query("m\u{FC}nchen.de", type: .a, server: Self.server) } == .invalidName)
        #expect(await failure { () throws(DNSError) in try await lookup.query("", type: .a, server: Self.server) } == .invalidName)
        #expect(transport.exchanges.isEmpty)
    }

    @Test("what the transport reports is passed on", arguments: [DNSError.timeout, .cancelled, .failed(code: 1000 + ECONNREFUSED)])
    func transportErrors(error: DNSError) async {
        let transport = FakeDNSTransport(failure: error)
        let lookup = lookup(transport)
        #expect(await failure { () throws(DNSError) in try await lookup.query("seine.test", type: .a, server: Self.server) } == error)
        #expect(transport.exchanges.count == 1)
    }
}

@Suite("A DNS lookup at a server on the loopback address")
struct DNSLoopbackTests {
    static let loopback = IPv4Address(127, 0, 0, 1)
    static let address = WireRecord(type: 1, ttl: 120, data: [192, 0, 2, 7])

    func lookup(port: UInt16) -> DNSLookup {
        DNSLookup(resolver: FakeDNS(), configuration: FakeDNSConfiguration(), client: DNSClient(port: port))
    }

    func failure(_ work: () async throws(DNSError) -> DNSAnswer) async -> DNSError? {
        do throws(DNSError) {
            _ = try await work()
            return nil
        } catch {
            return error
        }
    }

    @Test("a real UDP question gets the answer of the responder", .enabled(if: Environment.allowsDatagrams, "this environment forbids UDP sockets"))
    func datagram() async throws {
        let server = try #require(LoopbackDNSServer { query, _ in
            // A forged answer first: the right question under another number.
            [dnsReply(to: query, records: [WireRecord(type: 1, data: [6, 6, 6, 6])], id: (UInt16(query[0]) << 8 | UInt16(query[1])) &+ 1),
             dnsReply(to: query, records: [Self.address])]
        })
        let answer = try await lookup(port: server.port).query("seine.test", type: .a, timeout: .seconds(2), server: Self.loopback)
        await server.stop()
        #expect(answer.records == [DNSRecord(name: "seine.test", type: .a, ttl: 120, value: "192.0.2.7", priority: nil)])
        #expect(answer.resolver == "127.0.0.1")
        #expect(server.served == [.datagram])
    }

    @Test("a cut off UDP answer is fetched whole over a real TCP connection", .enabled(if: Environment.allowsDatagrams, "this environment forbids UDP sockets"))
    func stream() async throws {
        // Too many strings for one datagram of 512 bytes.
        let texts = (0..<40).map { WireRecord(type: 16, data: [20] + Array(String(format: "record-number-%06d", $0).utf8)) }
        let server = try #require(LoopbackDNSServer { query, channel in
            channel == .datagram ? [dnsReply(to: query, isTruncated: true)] : [dnsReply(to: query, records: texts)]
        })
        let answer = try await lookup(port: server.port).query("seine.test", type: .txt, timeout: .seconds(2), server: Self.loopback)
        await server.stop()
        #expect(answer.records.count == 40)
        #expect(answer.records.last?.value == "\"record-number-000039\"")
        #expect(server.served == [.datagram, .stream])
    }

    @Test("a server that stays silent costs the timeout and no more", .enabled(if: Environment.allowsDatagrams, "this environment forbids UDP sockets"))
    func silent() async throws {
        let server = try #require(LoopbackDNSServer { _, _ in [] })
        let lookup = lookup(port: server.port)
        let started = ContinuousClock.now
        let error = await failure { () throws(DNSError) in try await lookup.query("seine.test", type: .a, timeout: .milliseconds(100), server: Self.loopback) }
        let took = started.duration(to: .now)
        await server.stop()
        #expect(error == .timeout)
        #expect(took >= .milliseconds(90) && took < .milliseconds(900))
    }

    @Test("a port nobody listens on is reported as refused, long before the timeout", .enabled(if: Environment.allowsDatagrams, "this environment forbids UDP sockets"))
    func refused() async throws {
        // A port that was just in use and is free again.
        let server = try #require(LoopbackDNSServer { _, _ in [] })
        let port = server.port
        await server.stop()
        let lookup = lookup(port: port)
        let started = ContinuousClock.now
        let error = await failure { () throws(DNSError) in try await lookup.query("seine.test", type: .a, timeout: .seconds(5), server: Self.loopback) }
        #expect(error == .failed(code: 1000 + ECONNREFUSED))
        #expect(started.duration(to: .now) < .seconds(2))
    }

    @Test("cancelling ends a real lookup at once", .enabled(if: Environment.allowsDatagrams, "this environment forbids UDP sockets"))
    func cancelled() async throws {
        let server = try #require(LoopbackDNSServer { _, _ in [] })
        let lookup = lookup(port: server.port)
        let started = ContinuousClock.now
        let task = Task { () -> DNSError? in
            do throws(DNSError) {
                _ = try await lookup.query("seine.test", type: .a, timeout: .seconds(20), server: Self.loopback)
                return nil
            } catch {
                return error
            }
        }
        try await Task.sleep(for: .milliseconds(30))
        task.cancel()
        #expect(await task.value == .cancelled)
        #expect(started.duration(to: .now) < .seconds(2))
        await server.stop()
    }
}
