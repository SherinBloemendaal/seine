import Darwin

/// Asks one DNS question at one server and checks that what comes back is the answer to it.
struct DNSClient: Sendable {
    /// The answer as it arrived, and as it was read.
    struct Reply: Sendable {
        var bytes: [UInt8]
        var message: DNSMessage
    }

    var transport: any DNSTransport = SocketDNSTransport()
    /// The port servers listen on. Only a test asks another one.
    var port: UInt16 = 53

    /// Asks over UDP, and once more over TCP when the answer was cut off. The timeout covers
    /// both together.
    ///
    /// Each question carries a random number, and only a message with that number and that
    /// same question in it counts as the answer. Throws `notFound` when the server says the
    /// name does not exist, and `failed` with its response code for any other refusal.
    func ask(_ question: DNSQuestion, at server: IPv4Address, timeout: Duration) async throws(DNSError) -> Reply {
        let id = UInt16.random(in: .min ... .max)
        guard let query = DNSMessage.query(id: id, question: question) else { throw .invalidName }
        let deadline = ContinuousClock.now + timeout
        let accepting: @Sendable ([UInt8]) -> Bool = { bytes in
            DNSMessage.parse(bytes)?.answers(question, id: id) == true
        }

        var reply = try read(await transport.exchange(query, with: server, port: port, over: .datagram, timeout: timeout, accepting: accepting))
        if reply.message.isTruncated {
            let left = ContinuousClock.now.duration(to: deadline)
            guard left > .zero else { throw .timeout }
            reply = try read(await transport.exchange(query, with: server, port: port, over: .stream, timeout: left, accepting: accepting))
            // Over a connection there is no size limit, so nothing can be cut off.
            guard !reply.message.isTruncated else { throw .socketFailure(EBADMSG) }
        }
        switch reply.message.responseCode {
        case 0: return reply
        case 3: throw .notFound
        default: throw .failed(code: Int32(reply.message.responseCode))
        }
    }

    private func read(_ bytes: [UInt8]) throws(DNSError) -> Reply {
        guard let message = DNSMessage.parse(bytes) else { throw .socketFailure(EBADMSG) }
        return Reply(bytes: bytes, message: message)
    }
}
