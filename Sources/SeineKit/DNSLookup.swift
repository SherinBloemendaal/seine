/// The kinds of DNS record a lookup can ask for. The raw value is the type number on the wire.
public enum DNSRecordType: UInt16, CaseIterable, Hashable, Sendable, CustomStringConvertible {
    case a = 1
    case ns = 2
    case cname = 5
    case soa = 6
    case ptr = 12
    case mx = 15
    case txt = 16
    case aaaa = 28
    case srv = 33

    /// The name as it is always written: `A`, `AAAA`, `MX`.
    public var description: String {
        switch self {
        case .a: "A"
        case .ns: "NS"
        case .cname: "CNAME"
        case .soa: "SOA"
        case .ptr: "PTR"
        case .mx: "MX"
        case .txt: "TXT"
        case .aaaa: "AAAA"
        case .srv: "SRV"
        }
    }
}

/// One record of a DNS answer.
public struct DNSRecord: Hashable, Sendable {
    /// The name the record belongs to, without the closing dot.
    public var name: String
    public var type: DNSRecordType
    /// How many seconds the record may be kept.
    public var ttl: Int
    /// The content, readable:
    /// - A and AAAA: the address.
    /// - CNAME, NS and PTR: the name pointed to.
    /// - MX: the mail server. Its preference is in `priority`.
    /// - SRV: weight, port and host, with spaces in between. Its priority is in `priority`.
    /// - TXT: every string between double quotes, with spaces in between.
    /// - SOA: primary server, mailbox, then serial, refresh, retry, expire and minimum.
    public var value: String
    /// The preference of an MX record or the priority of an SRV record: lower is tried first.
    /// Nil for every other type.
    public var priority: Int?

    public init(name: String, type: DNSRecordType, ttl: Int, value: String, priority: Int? = nil) {
        self.name = name
        self.type = type
        self.ttl = ttl
        self.value = value
        self.priority = priority
    }
}

/// What a DNS lookup found.
public struct DNSAnswer: Hashable, Sendable {
    /// The records, in the order the resolver gave them. When the name is an alias, the CNAME
    /// records that lead to the answer come along, also when another type was asked for.
    public var records: [DNSRecord]
    /// How long the lookup took.
    public var duration: Duration
    /// The server that was asked. For a lookup at a chosen server that is exactly that server.
    /// For a lookup through the system it is the first DNS server this Mac is set to use: the
    /// system resolver does not tell which server gave an answer, so that is the configured
    /// one, not a measured one. Nil then when no server is known, and for names under `local`,
    /// which are asked on the local network instead of at a server.
    public var resolver: String?

    public init(records: [DNSRecord], duration: Duration, resolver: String?) {
        self.records = records
        self.duration = duration
        self.resolver = resolver
    }
}

/// Why a DNS lookup gave no answer.
public enum DNSError: Error, Hashable, Sendable {
    /// The name does not exist, or has no record of the type asked for.
    case notFound
    /// No answer within the timeout.
    case timeout
    /// The text cannot be a DNS name: empty, too long, or with an empty or overlong part.
    case invalidName
    /// The lookup went wrong in another way. `code` tells how:
    /// - below zero: the `DNSServiceErrorType` value the system resolver reported;
    /// - 1 to 23, only with a chosen server: the response code that server gave, such as 2
    ///   (the server failed) or 5 (the server refuses to answer);
    /// - 1000 and up, only with a chosen server: 1000 plus the `errno` value of a socket call
    ///   that failed, such as 1061 when nothing listens on the server's DNS port.
    case failed(code: Int32)
    /// The task was cancelled before the answer came.
    case cancelled
}

/// One record as the resolver hands it over: the data still in wire format.
struct DNSRawRecord: Hashable, Sendable {
    var name: String
    /// The type number on the wire.
    var type: UInt16
    var ttl: UInt32
    var data: [UInt8]
}

/// Asks the DNS question. A protocol so tests need no resolver.
protocol DNSQuerying: Sendable {
    /// Every record the resolver gives for the name and type, aliases on the way included.
    func records(for name: String, type: UInt16, timeout: Duration) async throws(DNSError) -> [DNSRawRecord]
}

/// Looks up DNS records: through the resolver of the system, so with the same servers, search
/// rules and VPN settings every other program on this Mac gets, or at one server of choice.
public struct DNSLookup: Sendable {
    private let resolver: any DNSQuerying
    private let configuration: any DNSConfigurationReading
    private let client: DNSClient

    public init() {
        self.init(resolver: SystemDNSService(), configuration: SystemDNSConfiguration())
    }

    init(resolver: any DNSQuerying, configuration: any DNSConfigurationReading, client: DNSClient = DNSClient()) {
        self.resolver = resolver
        self.configuration = configuration
        self.client = client
    }

    /// Asks for the records of one type that `name` has.
    ///
    /// For `.ptr` the name may be an IPv4 address such as `192.168.1.10`: the question is then
    /// asked for its reverse name. Cancelling the task ends the lookup at once.
    ///
    /// - Parameter server: Nil asks the resolver of the system. With an address, the question
    ///   goes straight to that server and nowhere else: one UDP datagram to its port 53, and
    ///   once more over TCP when the answer was too large for a datagram. The settings of the
    ///   system (search domains, VPN rules) play no part then, and a name with characters
    ///   outside ASCII is refused as `invalidName`.
    public func query(
        _ name: String,
        type: DNSRecordType,
        timeout: Duration = .seconds(5),
        server: IPv4Address? = nil
    ) async throws(DNSError) -> DNSAnswer {
        let question = try Self.questionName(name, type: type)
        let started = ContinuousClock.now
        if let server {
            let asked = DNSQuestion(name: question, type: type.rawValue)
            let reply = try await client.ask(asked, at: server, timeout: timeout)
            let records = reply.message.records(in: reply.bytes, recordClass: asked.recordClass)
            guard records.contains(where: { $0.type == type }) else { throw .notFound }
            return DNSAnswer(records: records, duration: started.duration(to: .now), resolver: server.description)
        }
        let raw = try await resolver.records(for: question, type: type.rawValue, timeout: timeout)
        let duration = started.duration(to: .now)
        // A record whose data cannot be read is left out. So is one of a type nobody asked
        // for, which the resolver does not send.
        var records: [DNSRecord] = []
        for record in raw {
            guard let type = DNSRecordType(rawValue: record.type),
                  let parsed = DNSRecordData.parse(type: type, data: record.data)
            else { continue }
            let readable = DNSRecord(name: record.name, type: type, ttl: Int(record.ttl), value: parsed.value, priority: parsed.priority)
            if !records.contains(readable) { records.append(readable) }
        }
        guard records.contains(where: { $0.type == type }) else { throw .notFound }
        let servers = Self.isLocal(question) ? [] : await configuration.dnsConfiguration().servers
        return DNSAnswer(records: records, duration: duration, resolver: servers.first)
    }

    /// The name under which the DNS keeps the name of an address: the four numbers in reverse
    /// order, under `in-addr.arpa`. `192.168.1.10` gives `10.1.168.192.in-addr.arpa`.
    public static func reverseName(for address: IPv4Address) -> String {
        address.octets.reversed().map(String.init).joined(separator: ".") + ".in-addr.arpa"
    }

    /// The name to ask the question for, from what a person typed: without spaces around it
    /// and without the closing dot, and for a PTR question about an IPv4 address the reverse
    /// name of that address. Throws `invalidName` for a text that cannot be a DNS name.
    static func questionName(_ text: String, type: DNSRecordType) throws(DNSError) -> String {
        var name = text[...]
        while let first = name.first, first.isWhitespace { name = name.dropFirst() }
        while let last = name.last, last.isWhitespace { name = name.dropLast() }
        if type == .ptr, let address = IPv4Address(String(name)) {
            return reverseName(for: address)
        }
        if name.hasSuffix(".") { name = name.dropLast() }
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        guard !name.isEmpty, name.utf8.count <= 253,
              labels.allSatisfy({ (1...63).contains($0.utf8.count) }),
              name.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value != 0x7F })
        else { throw .invalidName }
        return String(name)
    }

    /// Names under `local` are asked on the local network (Bonjour), not at a DNS server.
    static func isLocal(_ name: String) -> Bool {
        let lowered = name.lowercased()
        return lowered == "local" || lowered.hasSuffix(".local")
    }
}
