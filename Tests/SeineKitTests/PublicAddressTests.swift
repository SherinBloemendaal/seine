import Darwin
import Testing
@testable import SeineKit

@Suite("The public address")
struct PublicAddressTests {
    static let sources: [PublicAddress.Source] = [.cloudflare, .openDNS]
    static let text = WireRecord(type: 16, recordClass: 3, ttl: 0, data: [13] + Array("203.0.113.187".utf8))
    static let address = WireRecord(type: 1, ttl: 0, data: [203, 0, 113, 9])

    func failure(_ work: () async throws(DNSError) -> String) async -> DNSError? {
        do throws(DNSError) {
            _ = try await work()
            return nil
        } catch {
            return error
        }
    }

    @Test("the two sources are the documented ones")
    func documented() {
        #expect(PublicAddress.Source.cloudflare.server == IPv4Address(1, 1, 1, 1))
        #expect(PublicAddress.Source.cloudflare.question == DNSQuestion(name: "whoami.cloudflare", type: 16, recordClass: 3))
        #expect(PublicAddress.Source.openDNS.server == IPv4Address(208, 67, 222, 222))
        #expect(PublicAddress.Source.openDNS.question == DNSQuestion(name: "myip.opendns.com", type: 1, recordClass: 1))
    }

    @Test("one question to Cloudflare, and the address in its answer")
    func cloudflare() async throws {
        let transport = FakeDNSTransport { query, _ in [dnsReply(to: query, records: [Self.text])] }
        let address = try await PublicAddress.lookup(timeout: .seconds(3), sources: Self.sources, client: DNSClient(transport: transport))
        #expect(address == "203.0.113.187")
        #expect(transport.exchanges.count == 1)
        let exchange = transport.exchanges[0]
        #expect(exchange.server == IPv4Address(1, 1, 1, 1))
        #expect(exchange.port == 53)
        #expect(exchange.channel == .datagram)
        #expect(DNSMessage.parse(exchange.query)?.question == DNSQuestion(name: "whoami.cloudflare", type: 16, recordClass: 3))
        // The second source keeps half of the time in reserve.
        #expect(exchange.timeout <= .milliseconds(1500))
        #expect(exchange.timeout > .milliseconds(1000))
    }

    @Test("when Cloudflare gives no answer, OpenDNS is asked", arguments: [DNSError.timeout, .failed(code: 5), .failed(code: 1000 + ECONNREFUSED)])
    func fallback(first: DNSError) async throws {
        let transport = FakeDNSTransport { query, _ in
            guard DNSMessage.parse(query)?.question?.name == "myip.opendns.com" else {
                if case let .failed(code) = first, code < 1000 { return [dnsReply(to: query, code: UInt8(code))] }
                return []
            }
            return [dnsReply(to: query, records: [Self.address])]
        }
        let address = try await PublicAddress.lookup(timeout: .seconds(3), sources: Self.sources, client: DNSClient(transport: transport))
        #expect(address == "203.0.113.9")
        #expect(transport.exchanges.map(\.server) == [IPv4Address(1, 1, 1, 1), IPv4Address(208, 67, 222, 222)])
        #expect(DNSMessage.parse(transport.exchanges[1].query)?.question == DNSQuestion(name: "myip.opendns.com", type: 1))
    }

    @Test("an answer that holds no address is not passed on, and the other source is asked", arguments: [
        WireRecord(type: 16, recordClass: 3, data: [5] + Array("hello".utf8)),
        WireRecord(type: 16, recordClass: 3, data: [7] + Array("1.2.3.4".utf8) + [7] + Array("5.6.7.8".utf8)),
        WireRecord(type: 16, recordClass: 3, data: [9] + Array("1.2.3.999".utf8)),
        WireRecord(type: 16, recordClass: 1, data: [7] + Array("1.2.3.4".utf8)),
        WireRecord(type: 1, recordClass: 3, data: [1, 2, 3, 4]),
        WireRecord(type: 16, recordClass: 3, data: [200, 1, 2]),
    ])
    func noAddress(record: WireRecord) async throws {
        let transport = FakeDNSTransport { query, _ in
            let isSecond = DNSMessage.parse(query)?.question?.name == "myip.opendns.com"
            return [dnsReply(to: query, records: [isSecond ? Self.address : record])]
        }
        let address = try await PublicAddress.lookup(timeout: .seconds(3), sources: Self.sources, client: DNSClient(transport: transport))
        #expect(address == "203.0.113.9")
        #expect(transport.exchanges.count == 2)
    }

    @Test("when neither answers, the error of the last one is given")
    func bothFail() async {
        let silent = FakeDNSTransport()
        #expect(await failure { () throws(DNSError) in
            try await PublicAddress.lookup(timeout: .seconds(3), sources: Self.sources, client: DNSClient(transport: silent))
        } == .timeout)
        #expect(silent.exchanges.count == 2)
        let useless = FakeDNSTransport { query, _ in [dnsReply(to: query)] }
        #expect(await failure { () throws(DNSError) in
            try await PublicAddress.lookup(timeout: .seconds(3), sources: Self.sources, client: DNSClient(transport: useless))
        } == .notFound)
    }

    @Test("a cancelled lookup does not go on to the second source")
    func cancelled() async {
        let transport = FakeDNSTransport(failure: .cancelled)
        #expect(await failure { () throws(DNSError) in
            try await PublicAddress.lookup(timeout: .seconds(3), sources: Self.sources, client: DNSClient(transport: transport))
        } == .cancelled)
        #expect(transport.exchanges.count == 1)
    }

    @Test("no time at all means no question at all")
    func noTime() async {
        let transport = FakeDNSTransport()
        #expect(await failure { () throws(DNSError) in
            try await PublicAddress.lookup(timeout: .zero, sources: Self.sources, client: DNSClient(transport: transport))
        } == .timeout)
        #expect(transport.exchanges.isEmpty)
    }

    @Test("a real question in the class CH over loopback UDP", .enabled(if: Environment.allowsDatagrams, "this environment forbids UDP sockets"))
    func loopback() async throws {
        let server = try #require(LoopbackDNSServer { query, _ in [dnsReply(to: query, records: [Self.text])] })
        let source = PublicAddress.Source(server: IPv4Address(127, 0, 0, 1), question: PublicAddress.Source.cloudflare.question)
        let address = try await PublicAddress.lookup(timeout: .seconds(2), sources: [source], client: DNSClient(port: server.port))
        await server.stop()
        #expect(address == "203.0.113.187")
    }
}
