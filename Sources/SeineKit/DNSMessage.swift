/// What a DNS question asks: a name, a record type and a class, the last two as their numbers
/// on the wire.
struct DNSQuestion: Hashable, Sendable {
    /// The class every ordinary question is asked in ("IN", the internet).
    static let internet: UInt16 = 1
    /// The class servers answer questions about themselves in ("CH", chaos).
    static let chaos: UInt16 = 3

    var name: String
    var type: UInt16
    var recordClass: UInt16 = DNSQuestion.internet

    /// The same question, whatever the capitals in the name: DNS names do not tell them apart.
    func matches(_ other: DNSQuestion) -> Bool {
        type == other.type && recordClass == other.recordClass && name.lowercased() == other.name.lowercased()
    }
}

/// A DNS message as it goes over the wire (RFC 1035): written for a question, read for an
/// answer. Pure: the reader only looks at the bytes it is given, never reads past them, and
/// always ends, whatever counts and lengths they claim.
struct DNSMessage: Equatable, Sendable {
    /// One record of the answer. Its data stays in the message, because names in it may point
    /// to other places of the message.
    struct Answer: Equatable, Sendable {
        var name: String
        var type: UInt16
        var recordClass: UInt16
        var ttl: UInt32
        /// Where in the message the data of the record is.
        var data: Range<Int>
    }

    var id: UInt16
    var isResponse: Bool
    /// The answer did not fit in one datagram and was cut off: ask again over TCP.
    var isTruncated: Bool
    /// What the server says about the question: 0 is fine, 3 means the name does not exist.
    var responseCode: Int
    var question: DNSQuestion?
    var answers: [Answer]

    /// One question, with the wish that the server looks the answer up elsewhere when it does
    /// not have it ("recursion desired"). Nil when the name cannot be written: an empty or
    /// overlong part, more than 253 bytes in all, or a character outside ASCII (a name with
    /// such characters has to be converted to its `xn--` form first, which this does not do).
    static func query(id: UInt16, question: DNSQuestion) -> [UInt8]? {
        let labels = question.name.split(separator: ".", omittingEmptySubsequences: false)
        guard !question.name.isEmpty, question.name.utf8.count <= 253,
              labels.allSatisfy({ (1...63).contains($0.utf8.count) }),
              question.name.utf8.allSatisfy({ $0 > 0x20 && $0 < 0x7F })
        else { return nil }
        var message: [UInt8] = [
            UInt8(id >> 8), UInt8(id & 0xFF),
            0x01, 0x00,
            0, 1, 0, 0, 0, 0, 0, 0,
        ]
        for label in labels {
            message.append(UInt8(label.utf8.count))
            message.append(contentsOf: label.utf8)
        }
        message.append(0)
        message.append(contentsOf: [
            UInt8(question.type >> 8), UInt8(question.type & 0xFF),
            UInt8(question.recordClass >> 8), UInt8(question.recordClass & 0xFF),
        ])
        return message
    }

    /// Reads a message: its header, its question and its answer records. What follows the
    /// answers (the authority and additional records) is not looked at. Nil for bytes that are
    /// not a whole message. Only a message that says it was cut off may end in the middle of
    /// its answers; the records that are whole are then given.
    static func parse(_ bytes: [UInt8]) -> DNSMessage? {
        guard bytes.count >= 12 else { return nil }
        func number(at offset: Int) -> Int {
            Int(bytes[offset]) << 8 | Int(bytes[offset + 1])
        }
        var message = DNSMessage(
            id: UInt16(number(at: 0)),
            isResponse: bytes[2] & 0x80 != 0,
            isTruncated: bytes[2] & 0x02 != 0,
            responseCode: Int(bytes[3] & 0x0F),
            question: nil,
            answers: []
        )
        var cursor = 12
        for index in 0..<number(at: 4) {
            guard let name = DNSWire.name(in: bytes, at: cursor), name.end + 4 <= bytes.count else { return nil }
            if index == 0 {
                message.question = DNSQuestion(name: name.name, type: UInt16(number(at: name.end)), recordClass: UInt16(number(at: name.end + 2)))
            }
            cursor = name.end + 4
        }
        for _ in 0..<number(at: 6) {
            guard let name = DNSWire.name(in: bytes, at: cursor), name.end + 10 <= bytes.count,
                  name.end + 10 + number(at: name.end + 8) <= bytes.count
            else { return message.isTruncated ? message : nil }
            let start = name.end + 10
            let end = start + number(at: name.end + 8)
            message.answers.append(Answer(
                name: name.name,
                type: UInt16(number(at: name.end)),
                recordClass: UInt16(number(at: name.end + 2)),
                ttl: bytes[(name.end + 4)..<(name.end + 8)].reduce(UInt32(0)) { $0 << 8 | UInt32($1) },
                data: start..<end
            ))
            cursor = end
        }
        return message
    }

    /// Whether this is the answer to that question: an answer at all, with the same number
    /// and the same single question in it. Anything else did not come from the server that
    /// was asked, or is about something else.
    func answers(_ asked: DNSQuestion, id: UInt16) -> Bool {
        isResponse && self.id == id && question.map(asked.matches) == true
    }

    /// The answer records as text, read out of the message they came in: those of the class
    /// that was asked for and of a type this module reads. A record with damaged data is left
    /// out, and so is one that is in twice.
    func records(in bytes: [UInt8], recordClass: UInt16) -> [DNSRecord] {
        var records: [DNSRecord] = []
        for answer in answers where answer.recordClass == recordClass {
            guard let type = DNSRecordType(rawValue: answer.type),
                  let parsed = DNSRecordData.parse(type: type, in: bytes, at: answer.data)
            else { continue }
            let record = DNSRecord(name: answer.name, type: type, ttl: Int(answer.ttl), value: parsed.value, priority: parsed.priority)
            if !records.contains(record) { records.append(record) }
        }
        return records
    }
}
