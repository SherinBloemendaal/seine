/// Finds the address the rest of the internet sees this network as.
///
/// This is the one thing in SeineKit that talks to a server outside the local network, and it
/// only does so when `lookup` is called. Call it when the user asks for it, never on its own.
public enum PublicAddress {
    /// Where the question can be asked: a public DNS server that answers one special question
    /// with the address the question came from.
    struct Source: Hashable, Sendable {
        var server: IPv4Address
        var question: DNSQuestion

        /// Cloudflare's resolver: the TXT record `whoami.cloudflare` in the class CH.
        static let cloudflare = Source(
            server: IPv4Address(1, 1, 1, 1),
            question: DNSQuestion(name: "whoami.cloudflare", type: DNSRecordType.txt.rawValue, recordClass: DNSQuestion.chaos)
        )
        /// The OpenDNS resolver of Cisco: the A record of `myip.opendns.com`.
        static let openDNS = Source(
            server: IPv4Address(208, 67, 222, 222),
            question: DNSQuestion(name: "myip.opendns.com", type: DNSRecordType.a.rawValue)
        )
    }

    /// The public IPv4 address of this network, as text.
    ///
    /// Sends one DNS question over UDP to port 53 of Cloudflare's public resolver at
    /// `1.1.1.1`: the TXT record `whoami.cloudflare` in the class CH, which that server
    /// answers with the address the question came from. Only when that gives no answer, the
    /// same is tried once at the OpenDNS resolver `208.67.222.222` (run by Cisco), with a
    /// question for the A record of `myip.opendns.com`. Nothing else is contacted and no
    /// HTTP is used. Either server sees what any server sees of a visitor: the public address
    /// itself.
    ///
    /// - Parameter timeout: For both attempts together. The first gets half of it.
    /// - Throws: `timeout` when neither server answered in time, `notFound` when an answer
    ///   came that holds no address, `cancelled` when the task was cancelled, `failed` for
    ///   anything else.
    public static func lookup(timeout: Duration = .seconds(3)) async throws(DNSError) -> String {
        try await lookup(timeout: timeout, sources: [.cloudflare, .openDNS], client: DNSClient())
    }

    /// Asks the sources in turn until one gives an address. The error of the last one is
    /// thrown when none does.
    static func lookup(timeout: Duration, sources: [Source], client: DNSClient) async throws(DNSError) -> String {
        let deadline = ContinuousClock.now + timeout
        var failure = DNSError.notFound
        for (index, source) in sources.enumerated() {
            let left = ContinuousClock.now.duration(to: deadline)
            guard left > .zero else { throw .timeout }
            // Every source but the last leaves half of the time that is left to the others.
            let share = index == sources.count - 1 ? left : left / 2
            do throws(DNSError) {
                let reply = try await client.ask(source.question, at: source.server, timeout: share)
                if let address = address(in: reply, for: source.question) { return address }
                failure = .notFound
            } catch {
                if error == .cancelled { throw error }
                failure = error
            }
        }
        throw failure
    }

    /// The address in the answer: the value of an A record, or the one string of a TXT
    /// record. Nil when the answer holds no such record or what it holds is not an IPv4
    /// address, so that a server that answers with something else is never passed on as fact.
    static func address(in reply: DNSClient.Reply, for question: DNSQuestion) -> String? {
        for answer in reply.message.answers where answer.type == question.type && answer.recordClass == question.recordClass {
            let text: String?
            switch DNSRecordType(rawValue: answer.type) {
            case .a:
                text = DNSRecordData.parse(type: .a, in: reply.bytes, at: answer.data)?.value
            case .txt:
                text = DNSRecordData.strings(in: reply.bytes, at: answer.data).flatMap { strings in
                    strings.count == 1 ? String(decoding: strings[0], as: UTF8.self) : nil
                }
            default:
                text = nil
            }
            if let text, let address = IPv4Address(text) { return address.description }
        }
        return nil
    }
}
