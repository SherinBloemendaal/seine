/// Builds ICMP echo requests ("ping") and reads the replies.
enum ICMPEcho {
    /// What an echo reply says about the request it answers.
    struct Reply: Equatable, Sendable {
        let identifier: UInt16
        let sequence: UInt16
    }

    /// The filler every request carries. Its content means nothing; some devices drop echo
    /// requests without any payload.
    static let payload: [UInt8] = Array("SeineKit network scan".utf8)

    /// One echo request, ready to send: type 8, code 0, checksum, identifier, sequence, payload.
    static func request(identifier: UInt16, sequence: UInt16, payload: [UInt8] = ICMPEcho.payload) -> [UInt8] {
        var packet: [UInt8] = [
            8, 0, 0, 0,
            UInt8(identifier >> 8), UInt8(identifier & 0xFF),
            UInt8(sequence >> 8), UInt8(sequence & 0xFF),
        ]
        packet.append(contentsOf: payload)
        let sum = checksum(packet)
        packet[2] = UInt8(sum >> 8)
        packet[3] = UInt8(sum & 0xFF)
        return packet
    }

    /// The Internet checksum: the one's complement of the one's complement sum of the bytes
    /// taken as 16-bit words, with an odd last byte padded with zero. Over a message that
    /// already carries a correct checksum the result is zero.
    static func checksum(_ bytes: some Collection<UInt8>) -> UInt16 {
        var sum: UInt32 = 0
        var high = true
        for byte in bytes {
            sum += high ? UInt32(byte) << 8 : UInt32(byte)
            high.toggle()
            // Fold as we go, so a message of any length cannot overflow.
            sum = (sum & 0xFFFF) + (sum >> 16)
        }
        sum = (sum & 0xFFFF) + (sum >> 16)
        return ~UInt16(truncatingIfNeeded: sum)
    }

    /// Reads an echo reply from what the socket received. Nil for anything else: another ICMP
    /// type, a damaged message, something too short.
    ///
    /// macOS hands a datagram ICMP socket the whole IP packet, header first; other systems hand
    /// over the ICMP message alone. Both are accepted: an IP header starts with version 4 in
    /// its high four bits, which no echo reply (type 0) does.
    static func reply(in datagram: [UInt8]) -> Reply? {
        var message = datagram[...]
        if let first = datagram.first, first >> 4 == 4 {
            let headerLength = Int(first & 0x0F) * 4
            guard headerLength >= 20, datagram.count >= headerLength + 8, datagram[9] == 1 else { return nil }
            message = datagram[headerLength...]
        }
        guard message.count >= 8 else { return nil }
        let bytes = Array(message)
        guard bytes[0] == 0, bytes[1] == 0, checksum(bytes) == 0 else { return nil }
        return Reply(
            identifier: UInt16(bytes[4]) << 8 | UInt16(bytes[5]),
            sequence: UInt16(bytes[6]) << 8 | UInt16(bytes[7])
        )
    }
}
