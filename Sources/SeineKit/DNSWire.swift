import Darwin

/// Reads domain names as DNS writes them on the wire. Pure: it only looks at the bytes it is
/// given, never reads past them, and always ends, whatever the bytes claim.
enum DNSWire {
    /// The longest a name may be on the wire, length bytes included (RFC 1035).
    static let maximumNameLength = 255

    /// Reads the name that starts at `offset` in `message`.
    ///
    /// A name is a row of labels, each a length byte followed by that many bytes, closed by a
    /// zero. To save room a name may end in a pointer instead: two bytes that say "the rest is
    /// at that offset of the message" (name compression). A pointer is only followed when it
    /// points to before the stretch of labels it closes. Every jump therefore lands strictly
    /// earlier than the one before, so damaged or hostile input cannot make this loop.
    ///
    /// - Parameter followsPointers: False for bytes that are not a whole message, such as
    ///   record data that stands alone. There a pointer has nothing to point into, and a name
    ///   that holds one is refused.
    /// - Returns: The name without its closing dot (`.` for the root), and the offset just
    ///   past the name where it was written, which is not past a place it pointed to. Nil for
    ///   a name that is damaged, too long, or runs out of the message.
    static func name(in message: [UInt8], at offset: Int, followsPointers: Bool = true) -> (name: String, end: Int)? {
        guard offset >= 0 else { return nil }
        var labels: [String] = []
        var cursor = offset
        /// Where the stretch of labels being read began. A pointer must point to before it.
        var stretch = offset
        var end: Int?
        var length = 1
        while true {
            guard cursor < message.count else { return nil }
            let lead = Int(message[cursor])
            switch lead >> 6 {
            case 0 where lead == 0:
                return (labels.isEmpty ? "." : labels.joined(separator: "."), end ?? cursor + 1)
            case 0:
                guard cursor + 1 + lead <= message.count else { return nil }
                length += 1 + lead
                guard length <= maximumNameLength else { return nil }
                labels.append(text(of: message[(cursor + 1)...(cursor + lead)]))
                cursor += 1 + lead
            case 3:
                guard followsPointers, cursor + 1 < message.count else { return nil }
                let pointee = (lead & 0x3F) << 8 | Int(message[cursor + 1])
                guard pointee < stretch else { return nil }
                end = end ?? cursor + 2
                cursor = pointee
                stretch = pointee
            default:
                // The two other label kinds were never put to use.
                return nil
            }
        }
    }

    /// One label as text. A dot or backslash inside a label is written with a backslash in
    /// front, so it cannot be taken for the dot between labels. Control characters, and every
    /// byte from 128 up in a label that is not UTF-8, are written as a backslash and three
    /// decimal digits, the way zone files do.
    static func text(of label: some Collection<UInt8>) -> String {
        func escaped(_ value: UInt32) -> String {
            let digits = String(value)
            return "\\" + String(repeating: "0", count: 3 - digits.count) + digits
        }
        var text = ""
        if let valid = String(validating: label, as: UTF8.self) {
            for scalar in valid.unicodeScalars {
                switch scalar {
                case ".", "\\": text += "\\\(scalar)"
                case _ where scalar.value < 0x20 || scalar.value == 0x7F: text += escaped(scalar.value)
                default: text.unicodeScalars.append(scalar)
                }
            }
        } else {
            for byte in label {
                switch byte {
                case UInt8(ascii: "."), UInt8(ascii: "\\"): text += "\\" + String(UnicodeScalar(byte))
                case 0x20...0x7E: text.unicodeScalars.append(UnicodeScalar(byte))
                default: text += escaped(UInt32(byte))
                }
            }
        }
        return text
    }
}

/// Turns the data of a DNS record into something a person can read. Pure, and safe on any
/// input: data that is not what its type promises gives nil, never a crash.
enum DNSRecordData {
    struct Parsed: Equatable, Sendable {
        /// The data as text. See `DNSRecord.value` for the form per type.
        var value: String
        /// The preference of an MX record or the priority of an SRV record.
        var priority: Int?
    }

    /// Reads record data that stands alone, as the system resolver hands it over: with every
    /// name written out in full. A name that holds a pointer is refused, because there is no
    /// message for it to point into.
    static func parse(type: DNSRecordType, data: [UInt8]) -> Parsed? {
        parse(type: type, in: data, at: 0..<data.count, followsPointers: false)
    }

    /// Reads the record data at `range` of a whole DNS message. Names in the data may point
    /// back into the message.
    static func parse(type: DNSRecordType, in message: [UInt8], at range: Range<Int>) -> Parsed? {
        parse(type: type, in: message, at: range, followsPointers: true)
    }

    private static func parse(type: DNSRecordType, in message: [UInt8], at range: Range<Int>, followsPointers: Bool) -> Parsed? {
        guard range.lowerBound >= 0, range.upperBound <= message.count else { return nil }
        let start = range.lowerBound
        let end = range.upperBound
        /// A sixteen bit number, most significant byte first. The caller has checked the room.
        func number(at offset: Int) -> Int {
            Int(message[offset]) << 8 | Int(message[offset + 1])
        }
        func long(at offset: Int) -> UInt32 {
            message[offset..<(offset + 4)].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        }
        /// The name at `offset`, when it ends inside the record.
        func name(at offset: Int) -> (name: String, end: Int)? {
            guard offset < end, let found = DNSWire.name(in: message, at: offset, followsPointers: followsPointers),
                  found.end <= end
            else { return nil }
            return found
        }

        switch type {
        case .a:
            guard range.count == 4 else { return nil }
            return Parsed(value: message[range].map(String.init).joined(separator: "."))
        case .aaaa:
            guard range.count == 16 else { return nil }
            return ipv6(Array(message[range])).map { Parsed(value: $0) }
        case .ns, .cname, .ptr:
            guard let target = name(at: start), target.end == end else { return nil }
            return Parsed(value: target.name)
        case .mx:
            guard range.count > 2, let exchange = name(at: start + 2), exchange.end == end else { return nil }
            return Parsed(value: exchange.name, priority: number(at: start))
        case .srv:
            guard range.count > 6, let target = name(at: start + 6), target.end == end else { return nil }
            return Parsed(value: "\(number(at: start + 2)) \(number(at: start + 4)) \(target.name)", priority: number(at: start))
        case .soa:
            guard let primary = name(at: start), let mailbox = name(at: primary.end), mailbox.end + 20 == end else { return nil }
            let numbers = (0..<5).map { String(long(at: mailbox.end + 4 * $0)) }
            return Parsed(value: ([primary.name, mailbox.name] + numbers).joined(separator: " "))
        case .txt:
            guard let strings = strings(in: message, at: range) else { return nil }
            return Parsed(value: strings.map(quoted).joined(separator: " "))
        }
    }

    /// The strings of a TXT record as they are, without quotes: each a length byte followed
    /// by that many bytes. Nil when a string claims more bytes than the record has, or when
    /// there is no string at all.
    static func strings(in message: [UInt8], at range: Range<Int>) -> [[UInt8]]? {
        guard range.lowerBound >= 0, range.upperBound <= message.count else { return nil }
        var strings: [[UInt8]] = []
        var cursor = range.lowerBound
        while cursor < range.upperBound {
            let length = Int(message[cursor])
            guard cursor + 1 + length <= range.upperBound else { return nil }
            strings.append(Array(message[(cursor + 1)..<(cursor + 1 + length)]))
            cursor += 1 + length
        }
        return strings.isEmpty ? nil : strings
    }

    /// One string of a TXT record between double quotes, with a backslash in front of a quote
    /// or backslash inside it. Bytes that are not UTF-8 show as the replacement character.
    private static func quoted(_ bytes: [UInt8]) -> String {
        var text = "\""
        for scalar in String(decoding: bytes, as: UTF8.self).unicodeScalars {
            if scalar == "\"" || scalar == "\\" { text += "\\" }
            text.unicodeScalars.append(scalar)
        }
        return text + "\""
    }

    /// An IPv6 address in its usual short spelling.
    private static func ipv6(_ bytes: [UInt8]) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(AF_INET6, bytes, &buffer, socklen_t(buffer.count)) != nil else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
