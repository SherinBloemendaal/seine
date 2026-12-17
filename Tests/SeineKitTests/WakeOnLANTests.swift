import Darwin
import Testing
@testable import SeineKit

@Suite("Wake-on-LAN")
struct WakeOnLANTests {
    let mac = MACAddress(bytes: [0xA4, 0x83, 0xE7, 0x01, 0x02, 0x03])
    let broadcast = IPv4Address(192, 168, 1, 255)

    @Test("the magic packet, byte for byte")
    func magicPacket() throws {
        let packet = WakeOnLAN.magicPacket(for: try #require(mac))
        #expect(packet.count == 102)
        #expect(packet == [
            0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
            0xA4, 0x83, 0xE7, 0x01, 0x02, 0x03, 0xA4, 0x83, 0xE7, 0x01, 0x02, 0x03,
            0xA4, 0x83, 0xE7, 0x01, 0x02, 0x03, 0xA4, 0x83, 0xE7, 0x01, 0x02, 0x03,
            0xA4, 0x83, 0xE7, 0x01, 0x02, 0x03, 0xA4, 0x83, 0xE7, 0x01, 0x02, 0x03,
            0xA4, 0x83, 0xE7, 0x01, 0x02, 0x03, 0xA4, 0x83, 0xE7, 0x01, 0x02, 0x03,
            0xA4, 0x83, 0xE7, 0x01, 0x02, 0x03, 0xA4, 0x83, 0xE7, 0x01, 0x02, 0x03,
            0xA4, 0x83, 0xE7, 0x01, 0x02, 0x03, 0xA4, 0x83, 0xE7, 0x01, 0x02, 0x03,
            0xA4, 0x83, 0xE7, 0x01, 0x02, 0x03, 0xA4, 0x83, 0xE7, 0x01, 0x02, 0x03,
            0xA4, 0x83, 0xE7, 0x01, 0x02, 0x03, 0xA4, 0x83, 0xE7, 0x01, 0x02, 0x03,
        ])
        let zero = WakeOnLAN.magicPacket(for: try #require(MACAddress(bytes: [0, 0, 0, 0, 0, 0])))
        #expect(zero == [UInt8](repeating: 0xFF, count: 6) + [UInt8](repeating: 0, count: 96))
    }

    @Test("the packet goes to the broadcast address as often as asked, at least once", arguments: [(3, 3), (1, 1), (0, 1), (-2, 1)])
    func repeats(asked: Int, sent: Int) async throws {
        let mac = try #require(mac)
        let sender = FakeBroadcaster()
        try await WakeOnLAN.send(to: mac, broadcast: broadcast, port: 7, repeats: asked, through: sender, gap: .milliseconds(2))
        let expected = FakeBroadcaster.Sent(datagram: WakeOnLAN.magicPacket(for: mac), address: broadcast, port: 7)
        #expect(sender.sent == Array(repeating: expected, count: sent))
    }

    @Test("a refused send stops the rest and tells why")
    func refused() async throws {
        let mac = try #require(mac)
        let sender = FakeBroadcaster(failsFrom: 1)
        await #expect(throws: WakeError.sendFailed(code: EHOSTUNREACH)) {
            try await WakeOnLAN.send(to: mac, broadcast: broadcast, port: 9, repeats: 3, through: sender, gap: .milliseconds(2))
        }
        #expect(sender.sent.count == 1)
    }

    @Test("cancelling between two copies stops the sending")
    func cancelled() async throws {
        let mac = try #require(mac)
        let sender = FakeBroadcaster()
        let sending = Task { () async -> WakeError? in
            do throws(WakeError) {
                try await WakeOnLAN.send(to: mac, broadcast: broadcast, port: 9, repeats: 3, through: sender, gap: .seconds(60))
                return nil
            } catch {
                return error
            }
        }
        #expect(await eventually { sender.sent.count == 1 })
        sending.cancel()
        #expect(await sending.value == .cancelled)
        #expect(sender.sent.count == 1)
    }

    @Test("waiting for a device that wakes up gives the time it took")
    func wakes() async throws {
        let address = IPv4Address(10, 0, 0, 7)
        // Asleep for the first three pings.
        let socket = FakePingSocket(responders: [address], deaf: [address: 3])
        let pinger = Pinger(sockets: FakePingSockets(socket: socket))
        let started = ContinuousClock.now
        let took = try #require(await WakeOnLAN.waitUntilAwake(address, timeout: .seconds(5), pollInterval: .milliseconds(10), pinger: pinger))
        #expect(took >= .milliseconds(25))
        #expect(took <= started.duration(to: .now))
        #expect(socket.sent.count >= 4)
        #expect(await eventually { socket.isClosed })
    }

    @Test("a device that stays asleep gives nil when the patience runs out")
    func staysAsleep() async {
        let address = IPv4Address(10, 0, 0, 7)
        let socket = FakePingSocket(responders: [])
        let pinger = Pinger(sockets: FakePingSockets(socket: socket))
        let started = ContinuousClock.now
        // Long enough for a second ping on a machine that is busy with other tests.
        #expect(await WakeOnLAN.waitUntilAwake(address, timeout: .milliseconds(1500), pollInterval: .milliseconds(10), pinger: pinger) == nil)
        let waited = started.duration(to: .now)
        #expect(waited >= .milliseconds(1500) && waited < .seconds(15))
        #expect(socket.sent.count >= 2)
        #expect(await eventually { socket.isClosed })
    }

    @Test("cancelling the wait, or a Mac that may not ping, gives nil at once")
    func givesUp() async {
        let address = IPv4Address(10, 0, 0, 7)
        let socket = FakePingSocket(responders: [])
        let pinger = Pinger(sockets: FakePingSockets(socket: socket))
        let waiting = Task { await WakeOnLAN.waitUntilAwake(address, timeout: .seconds(60), pollInterval: .seconds(1), pinger: pinger) }
        #expect(await eventually { !socket.sent.isEmpty })
        let cancelled = ContinuousClock.now
        waiting.cancel()
        #expect(await waiting.value == nil)
        #expect(cancelled.duration(to: .now) < .seconds(1))
        #expect(await eventually { socket.isClosed })

        let forbidden = Pinger(sockets: FakePingSockets(socket: nil))
        let asked = ContinuousClock.now
        #expect(await WakeOnLAN.waitUntilAwake(address, timeout: .seconds(60), pollInterval: .seconds(1), pinger: forbidden) == nil)
        #expect(asked.duration(to: .now) < .seconds(1))
    }
}
