import Testing
@testable import SeineKit

/// Turns an echo request into the reply a host would send: same identifier, sequence and
/// payload, type 0, fresh checksum.
func echoReply(to request: [UInt8]) -> [UInt8] {
    var reply = request
    reply[0] = 0
    reply[2] = 0
    reply[3] = 0
    let sum = ICMPEcho.checksum(reply)
    reply[2] = UInt8(sum >> 8)
    reply[3] = UInt8(sum & 0xFF)
    return reply
}

/// Puts an IPv4 header in front of an ICMP message, the way macOS delivers it.
func wrappedInIPHeader(_ message: [UInt8], options: Int = 0) -> [UInt8] {
    let words = 5 + options
    var header = [UInt8](repeating: 0, count: words * 4)
    header[0] = 0x40 | UInt8(words)
    header[8] = 64
    header[9] = 1
    header[12...15] = [192, 168, 1, 20]
    header[16...19] = [192, 168, 1, 10]
    return header + message
}

@Suite("ICMP echo")
struct ICMPTests {
    @Test("the checksum of known bytes")
    func checksum() {
        // The example from RFC 1071: the words 0001 f203 f4f5 f6f7 sum to ddf2, complement 220d.
        #expect(ICMPEcho.checksum([0x00, 0x01, 0xF2, 0x03, 0xF4, 0xF5, 0xF6, 0xF7]) == 0x220D)
        #expect(ICMPEcho.checksum([UInt8]()) == 0xFFFF)
        #expect(ICMPEcho.checksum([0xFF, 0xFF]) == 0x0000)
        // An odd last byte counts as the high half of a word.
        #expect(ICMPEcho.checksum([0x12, 0x34, 0x56]) == ~UInt16(0x1234 + 0x5600))
        // Carries wrap around.
        #expect(ICMPEcho.checksum([0xFF, 0xFF, 0x00, 0x02]) == ~UInt16(0x0002))
    }

    @Test("a request has the right layout and a checksum that verifies")
    func request() {
        let packet = ICMPEcho.request(identifier: 0xBEEF, sequence: 0x0102, payload: [1, 2, 3, 4, 5])
        #expect(packet.count == 13)
        #expect(packet[0] == 8)
        #expect(packet[1] == 0)
        #expect(Array(packet[4...7]) == [0xBE, 0xEF, 0x01, 0x02])
        #expect(Array(packet[8...]) == [1, 2, 3, 4, 5])
        #expect(ICMPEcho.checksum(packet) == 0)
        #expect(packet[2] != 0 || packet[3] != 0)

        let standard = ICMPEcho.request(identifier: 1, sequence: 2)
        #expect(standard.count == 8 + ICMPEcho.payload.count)
        #expect(ICMPEcho.checksum(standard) == 0)
    }

    @Test("a reply without an IP header is read")
    func bareReply() {
        let reply = echoReply(to: ICMPEcho.request(identifier: 0x1234, sequence: 0xABCD))
        #expect(ICMPEcho.reply(in: reply) == ICMPEcho.Reply(identifier: 0x1234, sequence: 0xABCD))
    }

    @Test("a reply behind an IP header is read, with and without IP options")
    func wrappedReply() {
        let reply = echoReply(to: ICMPEcho.request(identifier: 7, sequence: 65_535))
        #expect(ICMPEcho.reply(in: wrappedInIPHeader(reply)) == ICMPEcho.Reply(identifier: 7, sequence: 65_535))
        #expect(ICMPEcho.reply(in: wrappedInIPHeader(reply, options: 2)) == ICMPEcho.Reply(identifier: 7, sequence: 65_535))
    }

    @Test("what is not a sound echo reply is ignored")
    func rejects() {
        let request = ICMPEcho.request(identifier: 7, sequence: 9)
        let reply = echoReply(to: request)
        // Our own request, as loopback hands it back.
        #expect(ICMPEcho.reply(in: request) == nil)
        #expect(ICMPEcho.reply(in: wrappedInIPHeader(request)) == nil)
        // A damaged payload.
        var damaged = reply
        damaged[10] ^= 0xFF
        #expect(ICMPEcho.reply(in: damaged) == nil)
        // A code other than zero.
        var coded = reply
        coded[1] = 1
        #expect(ICMPEcho.reply(in: coded) == nil)
        // Destination unreachable (type 3) with a valid checksum.
        var unreachable = reply
        unreachable[0] = 3
        unreachable[2] = 0
        unreachable[3] = 0
        let sum = ICMPEcho.checksum(unreachable)
        unreachable[2] = UInt8(sum >> 8)
        unreachable[3] = UInt8(sum & 0xFF)
        #expect(ICMPEcho.reply(in: unreachable) == nil)
        // Too short, with and without a header.
        #expect(ICMPEcho.reply(in: []) == nil)
        #expect(ICMPEcho.reply(in: Array(reply.prefix(7))) == nil)
        #expect(ICMPEcho.reply(in: Array(wrappedInIPHeader(reply).prefix(27))) == nil)
        // An IP header that claims to be shorter than an IP header can be.
        var shortHeader = wrappedInIPHeader(reply)
        shortHeader[0] = 0x44
        #expect(ICMPEcho.reply(in: shortHeader) == nil)
        // An IP packet that carries UDP, not ICMP.
        var udp = wrappedInIPHeader(reply)
        udp[9] = 17
        #expect(ICMPEcho.reply(in: udp) == nil)
    }
}
