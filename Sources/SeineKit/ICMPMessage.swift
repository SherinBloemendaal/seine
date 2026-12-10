/// One ICMP message as ping and traceroute read it: an answer to an echo request, or a
/// router's report that it could not pass one on.
///
/// macOS hands every ICMP message that arrives to every datagram ICMP socket that is open, and
/// leaves the identifier of a request as the sender chose it. The identifier is therefore
/// what tells the answers to one ping from those to another that runs at the same time.
struct ICMPMessage: Equatable, Sendable {
    /// The echo request an error message is about. A router quotes the start of the packet it
    /// dropped, which is enough to tell which request that was.
    struct Original: Equatable, Sendable {
        /// Where the request was going.
        var destination: IPv4Address
        var identifier: UInt16
        var sequence: UInt16
    }

    enum Kind: Equatable, Sendable {
        /// The host answered the request with this identifier and sequence number.
        case echoReply(identifier: UInt16, sequence: UInt16)
        /// A router dropped the request because it had passed as many routers as it was
        /// allowed to. This is what traceroute lives on.
        case timeExceeded(Original)
        /// A router, or the host itself, says the request cannot be delivered.
        case unreachable(Original)
    }

    var kind: Kind
    /// The time to live the message arrived with: what was left of it after every router on
    /// the way back. Nil when the system handed over the message without its IP header.
    var timeToLive: Int?
    /// The size of the ICMP message in bytes, header and payload, without the IP header.
    var length: Int

    /// Reads what a datagram ICMP socket received. Nil for anything else: another type, a
    /// damaged reply, something too short, an error about a packet that was not an echo
    /// request. Pure: it never reads past the bytes it is given, whatever lengths they claim.
    ///
    /// macOS hands over the whole IP packet, header first; other systems the ICMP message
    /// alone. Both are accepted, as in `ICMPEcho.reply(in:)`.
    static func parse(_ datagram: [UInt8]) -> ICMPMessage? {
        var message = datagram[...]
        var timeToLive: Int?
        if let first = datagram.first, first >> 4 == 4 {
            guard let headerLength = headerLength(of: datagram[...]), datagram[9] == 1 else { return nil }
            timeToLive = Int(datagram[8])
            message = datagram[headerLength...]
        }
        guard message.count >= 8 else { return nil }
        let bytes = Array(message)
        let kind: Kind
        switch (bytes[0], bytes[1]) {
        case (0, 0):
            guard ICMPEcho.checksum(bytes) == 0 else { return nil }
            kind = .echoReply(identifier: UInt16(bytes[4]) << 8 | UInt16(bytes[5]), sequence: UInt16(bytes[6]) << 8 | UInt16(bytes[7]))
        // The checksum of an error message is not looked at. macOS has checked it, and then
        // rewrites the length field of the quoted header into its own byte order before it
        // hands the message over, after which the checksum the router computed no longer fits.
        case (11, 0):
            guard let original = original(in: bytes[8...]) else { return nil }
            kind = .timeExceeded(original)
        case (3, _):
            guard let original = original(in: bytes[8...]) else { return nil }
            kind = .unreachable(original)
        default:
            return nil
        }
        return ICMPMessage(kind: kind, timeToLive: timeToLive, length: bytes.count)
    }

    /// The length of the IPv4 header that `packet` starts with. Nil when the bytes do not hold
    /// a whole header followed by at least the eight bytes of an ICMP header.
    private static func headerLength(of packet: ArraySlice<UInt8>) -> Int? {
        guard let first = packet.first, first >> 4 == 4 else { return nil }
        let length = Int(first & 0x0F) * 4
        guard length >= 20, packet.count >= length + 8 else { return nil }
        return length
    }

    /// The echo request quoted in an error message: its IP header and the first eight bytes of
    /// what followed.
    private static func original(in quoted: ArraySlice<UInt8>) -> Original? {
        guard let headerLength = headerLength(of: quoted) else { return nil }
        let packet = Array(quoted)
        // Protocol 1 is ICMP, type 8 an echo request.
        guard packet[9] == 1, packet[headerLength] == 8,
              let destination = IPv4Address(networkBytes: packet[16..<20])
        else { return nil }
        return Original(
            destination: destination,
            identifier: UInt16(packet[headerLength + 4]) << 8 | UInt16(packet[headerLength + 5]),
            sequence: UInt16(packet[headerLength + 6]) << 8 | UInt16(packet[headerLength + 7])
        )
    }
}
