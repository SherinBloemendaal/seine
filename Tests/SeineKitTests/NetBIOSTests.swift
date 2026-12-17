import Darwin
import Testing
@testable import SeineKit

/// A node status answer built by hand, the way a device sends it.
func netBIOSAnswer(
    transaction: UInt16,
    names: [(name: String, kind: UInt8, isGroup: Bool)],
    flags: [UInt8] = [0x84, 0x00],
    type: UInt16 = 0x21,
    withQuestion: Bool = false
) -> [UInt8] {
    let owner: [UInt8] = [32] + Array("CK".utf8) + [UInt8](repeating: UInt8(ascii: "A"), count: 30) + [0]
    var packet: [UInt8] = [UInt8(transaction >> 8), UInt8(transaction & 0xFF)] + flags
    packet += [0, withQuestion ? 1 : 0, 0, 1, 0, 0, 0, 0]
    if withQuestion { packet += owner + [0, 0x21, 0, 1] }
    var data: [UInt8] = [UInt8(names.count)]
    for entry in names {
        var bytes = Array(entry.name.utf8.prefix(15))
        bytes += [UInt8](repeating: 0x20, count: 15 - bytes.count)
        data += bytes + [entry.kind, entry.isGroup ? 0x84 : 0x04, 0x00]
    }
    // The statistics that follow the names: the MAC address and counters nobody fills in.
    data += [0x00, 0x11, 0x32, 0x01, 0x02, 0x03] + [UInt8](repeating: 0, count: 40)
    packet += owner + [UInt8(type >> 8), UInt8(type & 0xFF), 0, 1, 0, 0, 0, 0]
    packet += [UInt8(data.count >> 8), UInt8(data.count & 0xFF)] + data
    return packet
}

@Suite("NetBIOS node status")
struct NetBIOSTests {
    static let windows: [(name: String, kind: UInt8, isGroup: Bool)] = [
        ("WORKGROUP", 0x00, true),
        ("DESKTOP-7QK2", 0x00, false),
        ("DESKTOP-7QK2", 0x20, false),
        ("WORKGROUP", 0x1E, true),
    ]

    @Test("the request is the fifty bytes every device understands")
    func request() {
        let packet = NetBIOS.nodeStatusRequest(transaction: 0xBEEF)
        #expect(packet.count == 50)
        #expect(Array(packet.prefix(12)) == [0xBE, 0xEF, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0])
        #expect(packet[12] == 32)
        #expect(String(decoding: packet[13..<45], as: UTF8.self) == "CK" + String(repeating: "A", count: 30))
        #expect(Array(packet.suffix(5)) == [0, 0x00, 0x21, 0x00, 0x01])
    }

    @Test("the computer name is taken, not the workgroup that comes first")
    func computerName() {
        let answer = netBIOSAnswer(transaction: 7, names: Self.windows)
        #expect(NetBIOS.nodeName(in: answer, transaction: 7) == "DESKTOP-7QK2")
        // Also with the question repeated in front, as some devices do.
        #expect(NetBIOS.nodeName(in: netBIOSAnswer(transaction: 7, names: Self.windows, withQuestion: true), transaction: 7) == "DESKTOP-7QK2")
    }

    @Test("a device that only lists its file server name gives that")
    func serverName() {
        let answer = netBIOSAnswer(transaction: 7, names: [("MSHOME", 0x00, true), ("NASBOX", 0x20, false)])
        #expect(NetBIOS.nodeName(in: answer, transaction: 7) == "NASBOX")
    }

    @Test("no usable name gives nil", arguments: [
        [("WORKGROUP", UInt8(0x00), true)],
        [("\u{1}\u{2}__MSBROWSE__\u{2}", UInt8(0x01), true)],
        [("", UInt8(0x00), false)],
        [("CAF\u{E9}", UInt8(0x00), false)],
        [],
    ] as [[(String, UInt8, Bool)]])
    func noName(names: [(String, UInt8, Bool)]) {
        let answer = netBIOSAnswer(transaction: 7, names: names.map { (name: $0.0, kind: $0.1, isGroup: $0.2) })
        #expect(NetBIOS.nodeName(in: answer, transaction: 7) == nil)
    }

    @Test("an answer to another question, a question, an error and another record type are refused")
    func refused() {
        #expect(NetBIOS.nodeName(in: netBIOSAnswer(transaction: 7, names: Self.windows), transaction: 8) == nil)
        #expect(NetBIOS.nodeName(in: netBIOSAnswer(transaction: 7, names: Self.windows, flags: [0x04, 0x00]), transaction: 7) == nil)
        #expect(NetBIOS.nodeName(in: netBIOSAnswer(transaction: 7, names: Self.windows, flags: [0x84, 0x03]), transaction: 7) == nil)
        #expect(NetBIOS.nodeName(in: netBIOSAnswer(transaction: 7, names: Self.windows, type: 0x20), transaction: 7) == nil)
        #expect(NetBIOS.nodeName(in: NetBIOS.nodeStatusRequest(transaction: 7), transaction: 7) == nil)
    }

    @Test("an answer cut off anywhere, or with a count that claims more than there is, gives nil and never crashes")
    func malformed() {
        let answer = netBIOSAnswer(transaction: 7, names: Self.windows)
        // Without the statistics at the end the names are all still there.
        let namesEnd = answer.count - 46
        for length in 0..<namesEnd {
            #expect(NetBIOS.nodeName(in: Array(answer.prefix(length)), transaction: 7) == nil, "cut at \(length)")
        }
        var greedy = answer
        greedy[56] = 255
        #expect(NetBIOS.nodeName(in: greedy, transaction: 7) == nil)
        var long = answer
        long[54] = 0xFF
        long[55] = 0xFF
        #expect(NetBIOS.nodeName(in: long, transaction: 7) == nil)
        #expect(NetBIOS.nodeName(in: [], transaction: 0) == nil)
    }

    @Test("random bytes and randomly damaged answers never crash the reader")
    func noise() {
        var numbers = SteadyNumbers(state: 42)
        let answer = netBIOSAnswer(transaction: 7, names: Self.windows)
        for _ in 0..<2000 {
            let length = Int.random(in: 0...120, using: &numbers)
            let bytes = (0..<length).map { _ in UInt8.random(in: .min ... .max, using: &numbers) }
            _ = NetBIOS.nodeName(in: bytes, transaction: UInt16(bytes.first ?? 0) << 8 | UInt16(bytes.dropFirst().first ?? 0))
            var damaged = answer
            for _ in 0..<3 {
                damaged[Int.random(in: 2..<damaged.count, using: &numbers)] = UInt8.random(in: .min ... .max, using: &numbers)
            }
            _ = NetBIOS.nodeName(in: damaged, transaction: 7)
        }
    }
}

@Suite("NetBIOS against the real system")
struct NetBIOSIntegrationTests {
    static let loopback = IPv4Address(127, 0, 0, 1)

    @Test("a real question over loopback UDP gets the name a responder gives", .enabled(if: Environment.allowsDatagrams, "this environment forbids UDP sockets"))
    func answered() async throws {
        let server = try #require(LoopbackDNSServer { query, _ in
            let transaction = UInt16(query[0]) << 8 | UInt16(query[1])
            // First something that is not the answer, then the answer.
            return [[1, 2, 3], netBIOSAnswer(transaction: transaction, names: NetBIOSTests.windows)]
        })
        let name = await NetBIOSNodeStatus(port: server.port).name(of: Self.loopback, timeout: .seconds(2))
        await server.stop()
        #expect(name == "DESKTOP-7QK2")
    }

    @Test("a device that stays silent costs the timeout and no more", .enabled(if: Environment.allowsDatagrams, "this environment forbids UDP sockets"))
    func silent() async throws {
        let server = try #require(LoopbackDNSServer { _, _ in [] })
        let started = ContinuousClock.now
        let name = await NetBIOSNodeStatus(port: server.port).name(of: Self.loopback, timeout: .milliseconds(80))
        let took = started.duration(to: .now)
        await server.stop()
        #expect(name == nil)
        // The upper bound only has to show that it does not keep waiting: a machine that is busy
        // with other tests can be over a second late.
        #expect(took >= .milliseconds(70) && took < .seconds(10))
    }

    @Test("cancelling ends the question at once", .enabled(if: Environment.allowsDatagrams, "this environment forbids UDP sockets"))
    func cancelled() async throws {
        let server = try #require(LoopbackDNSServer { _, _ in [] })
        let port = server.port
        let started = ContinuousClock.now
        let task = Task { await NetBIOSNodeStatus(port: port).name(of: Self.loopback, timeout: .seconds(20)) }
        try await Task.sleep(for: .milliseconds(30))
        task.cancel()
        #expect(await task.value == nil)
        #expect(started.duration(to: .now) < .seconds(2))
        await server.stop()
    }
}
