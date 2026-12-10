import Darwin
import Testing
@testable import SeineKit

@Suite("Ping statistics")
struct PingStatisticsTests {
    @Test("nothing recorded gives no numbers, and no division by zero")
    func empty() {
        let statistics = PingStatistics()
        #expect(statistics.sent == 0)
        #expect(statistics.received == 0)
        #expect(statistics.lost == 0)
        #expect(statistics.lossFraction == 0)
        #expect(statistics.minimum == nil)
        #expect(statistics.maximum == nil)
        #expect(statistics.average == nil)
        #expect(statistics.standardDeviation == nil)
    }

    @Test("counts, extremes, mean and standard deviation of known round trips")
    func known() throws {
        var statistics = PingStatistics()
        // 2, 4, 4, 4, 5, 5, 7 and 9 ms: mean 5, standard deviation 2.
        for milliseconds in [2, 4, 4, 4, 5, 5, 7, 9] {
            statistics.recordReply(roundTripTime: .milliseconds(milliseconds))
        }
        statistics.recordTimeout()
        statistics.recordTimeout()
        #expect(statistics.sent == 10)
        #expect(statistics.received == 8)
        #expect(statistics.lost == 2)
        #expect(statistics.lossFraction == 0.2)
        #expect(statistics.minimum == .milliseconds(2))
        #expect(statistics.maximum == .milliseconds(9))
        let average = try #require(statistics.average)
        let deviation = try #require(statistics.standardDeviation)
        // Kept as fractions of a second, so exact to a few nanoseconds.
        #expect((.nanoseconds(-10) ... .nanoseconds(10)).contains(average - .milliseconds(5)))
        #expect((.nanoseconds(-10) ... .nanoseconds(10)).contains(deviation - .milliseconds(2)))
    }

    @Test("one answer has a deviation of zero, and only losses a loss of one")
    func edges() {
        var single = PingStatistics()
        single.recordReply(roundTripTime: .milliseconds(12))
        #expect(single.average == .milliseconds(12))
        #expect(single.standardDeviation == .zero)
        #expect(single.lossFraction == 0)

        var silent = PingStatistics()
        silent.recordTimeout()
        silent.recordTimeout()
        #expect(silent.lossFraction == 1)
        #expect(silent.average == nil)
    }

    @Test("events are counted as what they tell")
    func events() {
        var statistics = PingStatistics()
        statistics.record(.reply(sequence: 0, roundTripTime: .milliseconds(3), ttl: 64, bytes: 64))
        statistics.record(.timeout(sequence: 1))
        statistics.record(.failed(.socketUnavailable(code: EPERM)))
        statistics.record(.finished(PingStatistics()))
        var expected = PingStatistics()
        expected.recordReply(roundTripTime: .milliseconds(3))
        expected.recordTimeout()
        #expect(statistics == expected)
    }
}

@Suite("The ping series")
struct PingSeriesTests {
    let start = ContinuousClock.now

    func at(_ milliseconds: Int) -> ContinuousClock.Instant {
        start + .milliseconds(milliseconds)
    }

    @Test("requests go out one interval apart, numbered from zero, until the count is reached")
    func pacing() {
        var series = PingSeries(count: 3, interval: .milliseconds(100), timeout: .milliseconds(500))
        #expect(series.tick(at: at(0)).send == 0)
        #expect(series.nextWake == at(100))
        // Asked too early: nothing to do.
        #expect(series.tick(at: at(50)) == PingSeries.Step())
        #expect(series.tick(at: at(100)).send == 1)
        #expect(series.tick(at: at(200)).send == 2)
        // The count is reached: only the expiries are left to wait for.
        #expect(series.tick(at: at(300)).send == nil)
        #expect(series.nextWake == at(500))
        #expect(!series.isFinished)
    }

    @Test("an answer gives its request's round trip once, a silent request times out")
    func matching() {
        var series = PingSeries(count: 2, interval: .milliseconds(100), timeout: .milliseconds(150))
        _ = series.tick(at: at(0))
        _ = series.tick(at: at(100))
        #expect(series.receive(wireSequence: 7, at: at(110)) == nil)
        #expect(series.receive(wireSequence: 1, at: at(112)) == PingSeries.Match(sequence: 1, roundTrip: .milliseconds(12)))
        #expect(series.receive(wireSequence: 1, at: at(113)) == nil)
        let expired = series.tick(at: at(150))
        #expect(expired.timedOut == [0])
        #expect(expired.isFinished)
        #expect(series.nextWake == nil)
        // An answer that comes after its request was given up on counts for nothing.
        #expect(series.receive(wireSequence: 0, at: at(160)) == nil)
    }

    @Test("without a count the series never finishes")
    func endless() {
        var series = PingSeries(count: nil, interval: .milliseconds(10), timeout: .milliseconds(10))
        for beat in 0..<200 {
            let step = series.tick(at: at(beat * 10))
            #expect(step.send == beat)
            #expect(!step.isFinished)
            #expect(step.timedOut == (beat == 0 ? [] : [beat - 1]))
        }
        #expect(series.nextWake != nil)
    }

    @Test("a caller that fell behind does not make up for it with a burst")
    func lag() {
        var series = PingSeries(count: nil, interval: .milliseconds(100), timeout: .seconds(10))
        #expect(series.tick(at: at(0)).send == 0)
        #expect(series.tick(at: at(1000)).send == 1)
        #expect(series.tick(at: at(1001)).send == nil)
        #expect(series.nextWake == at(1100))
    }

    @Test("sequence numbers wrap on the wire but not in the count")
    func wrap() {
        var series = PingSeries(count: nil, interval: .milliseconds(10), timeout: .milliseconds(5))
        #expect(series.wireSequence(65_535) == 65_535)
        #expect(series.wireSequence(65_536) == 0)
        for beat in 0...65_536 { _ = series.tick(at: at(beat * 10)) }
        #expect(series.receive(wireSequence: 0, at: at(655_361)) == PingSeries.Match(sequence: 65_536, roundTrip: .milliseconds(1)))

        // The first request can carry any number on the wire; the count still starts at zero.
        var offset = PingSeries(count: 3, interval: .milliseconds(10), timeout: .seconds(1), wireOffset: 65_535)
        #expect(offset.wireSequence(0) == 65_535)
        #expect(offset.wireSequence(1) == 0)
        _ = offset.tick(at: at(0))
        _ = offset.tick(at: at(10))
        #expect(offset.receive(wireSequence: 1, at: at(12)) == nil)
        #expect(offset.receive(wireSequence: 0, at: at(12)) == PingSeries.Match(sequence: 1, roundTrip: .milliseconds(2)))
        #expect(offset.receive(wireSequence: 65_535, at: at(12)) == PingSeries.Match(sequence: 0, roundTrip: .milliseconds(12)))
    }

    @Test("nonsense settings are read as the nearest sane ones")
    func nonsense() {
        var none = PingSeries(count: -3, interval: .zero, timeout: .zero)
        #expect(none.isFinished)
        #expect(none.tick(at: at(0)) == PingSeries.Step(send: nil, timedOut: [], isFinished: true))
        var fast = PingSeries(count: nil, interval: .zero, timeout: .zero)
        #expect(fast.tick(at: at(0)).send == 0)
        #expect(fast.nextWake == at(1))
        #expect(fast.tick(at: at(1)).timedOut == [0])
        #expect(fast.nextWake == at(10))
    }
}

@Suite("A continuous ping")
struct PingerTests {
    let target = IPv4Address(10, 0, 0, 7)

    func options(count: Int?, timeout: Duration = .milliseconds(200), payloadSize: Int = 56) -> PingOptions {
        PingOptions(count: count, interval: .milliseconds(10), timeout: timeout, payloadSize: payloadSize)
    }

    @Test("every request is answered: replies in order, then the statistics", arguments: [true, false])
    func answered(wrapsInIPHeader: Bool) async throws {
        let socket = FakePingSocket(responders: [target], wrapsInIPHeader: wrapsInIPHeader)
        let events = await all(Pinger(sockets: FakePingSockets(socket: socket)).ping(target, options: options(count: 3)))
        #expect(events.count == 4)
        for (index, event) in events.prefix(3).enumerated() {
            guard case let .reply(sequence, roundTrip, ttl, bytes) = event else {
                Issue.record("event \(index) is \(event)")
                continue
            }
            #expect(sequence == index)
            #expect(roundTrip >= .zero && roundTrip < .milliseconds(200))
            // The time to live comes from the IP header, and is not made up without one.
            #expect(ttl == (wrapsInIPHeader ? 64 : nil))
            #expect(bytes == 64)
        }
        guard case let .finished(statistics) = events.last else {
            Issue.record("the last event is \(String(describing: events.last))")
            return
        }
        #expect(statistics.sent == 3)
        #expect(statistics.received == 3)
        #expect(statistics.lossFraction == 0)
        #expect(try #require(statistics.maximum) < .milliseconds(200))
        #expect(socket.sent.map(\.address) == [target, target, target])
        // On the wire the numbers start anywhere and count on from there.
        let first = try #require(socket.sent.first).sequence
        #expect(socket.sent.map(\.sequence) == [first, first &+ 1, first &+ 2])
        #expect(await eventually { socket.isClosed })
    }

    @Test("a request without answer is reported as lost and counted")
    func lost() async {
        // The host ignores the first two requests.
        let socket = FakePingSocket(responders: [target], deaf: [target: 2])
        let events = await all(Pinger(sockets: FakePingSockets(socket: socket)).ping(target, options: options(count: 3, timeout: .milliseconds(60))))
        #expect(events.count == 4)
        #expect(events.contains(.timeout(sequence: 0)))
        #expect(events.contains(.timeout(sequence: 1)))
        #expect(events.contains { if case .reply(sequence: 2, _, _, _) = $0 { true } else { false } })
        guard case let .finished(statistics) = events.last else {
            Issue.record("the last event is \(String(describing: events.last))")
            return
        }
        #expect(statistics.sent == 3)
        #expect(statistics.received == 1)
        #expect(statistics.lost == 2)
    }

    @Test("a host that never answers: all lost, no round-trip numbers")
    func silent() async {
        let socket = FakePingSocket(responders: [])
        let events = await all(Pinger(sockets: FakePingSockets(socket: socket)).ping(target, options: options(count: 2, timeout: .milliseconds(30))))
        #expect(events.prefix(2) == [.timeout(sequence: 0), .timeout(sequence: 1)])
        guard case let .finished(statistics) = events.last else {
            Issue.record("the last event is \(String(describing: events.last))")
            return
        }
        #expect(statistics.lossFraction == 1)
        #expect(statistics.average == nil)
    }

    @Test("the answers to somebody else's ping of the same host are not taken for its own")
    func overheard() async {
        let socket = OverhearingPingSocket()
        let events = await all(Pinger(sockets: OverhearingPingSockets(socket: socket)).ping(target, options: options(count: 2, timeout: .milliseconds(30))))
        #expect(socket.sentCount == 2)
        #expect(events.prefix(2) == [.timeout(sequence: 0), .timeout(sequence: 1)])
        #expect(events.count == 3)
    }

    @Test("the payload size sets the size of the packets, within bounds", arguments: [(0, 8), (56, 64), (100, 108), (-5, 8), (9000, 1480)])
    func payload(size: Int, bytes: Int) async {
        let socket = FakePingSocket(responders: [target])
        let events = await all(Pinger(sockets: FakePingSockets(socket: socket)).ping(target, options: options(count: 1, payloadSize: size)))
        guard case let .reply(_, _, _, received) = events.first else {
            Issue.record("the first event is \(String(describing: events.first))")
            return
        }
        #expect(received == bytes)
    }

    @Test("without a count it goes on until the reader stops, and then closes its socket")
    func untilStopped() async {
        let socket = FakePingSocket(responders: [target])
        var replies = 0
        for await event in Pinger(sockets: FakePingSockets(socket: socket)).ping(target, options: options(count: nil)) {
            guard case .reply = event else {
                Issue.record("unexpected \(event)")
                break
            }
            replies += 1
            if replies == 5 { break }
        }
        #expect(replies == 5)
        #expect(await eventually { socket.isClosed })
        // Nothing is sent after the end.
        let sent = socket.sent.count
        try? await Task.sleep(for: .milliseconds(40))
        #expect(socket.sent.count == sent)
    }

    @Test("cancelling the reading task ends the ping without a verdict")
    func cancelled() async {
        let socket = FakePingSocket(responders: [])
        let stream = Pinger(sockets: FakePingSockets(socket: socket)).ping(target, options: PingOptions(count: nil, interval: .seconds(30), timeout: .seconds(60)))
        let reading = Task { await all(stream) }
        #expect(await eventually { !socket.sent.isEmpty })
        let cancelled = ContinuousClock.now
        reading.cancel()
        #expect(await reading.value.isEmpty)
        #expect(cancelled.duration(to: .now) < .seconds(1))
        #expect(await eventually { socket.isClosed })
    }

    @Test("a count of zero finishes at once, with empty statistics")
    func nothingToDo() async {
        let socket = FakePingSocket(responders: [target])
        let events = await all(Pinger(sockets: FakePingSockets(socket: socket)).ping(target, options: options(count: 0)))
        #expect(events == [.finished(PingStatistics())])
        #expect(socket.sent.isEmpty)
    }

    @Test("an environment that forbids the socket fails the ping")
    func forbidden() async {
        let events = await all(Pinger(sockets: FakePingSockets(socket: nil)).ping(target))
        #expect(events == [.failed(.socketUnavailable(code: EPERM))])
    }
}

@Suite("ICMP messages")
struct ICMPMessageTests {
    let target = IPv4Address(93, 184, 216, 34)
    let request = ICMPEcho.request(identifier: 0x1234, sequence: 0x0A0B)

    @Test("an echo reply, with and without the IP header in front")
    func echoReply() {
        let reply = SeineKitTests.echoReply(to: request)
        #expect(ICMPMessage.parse(reply) == ICMPMessage(kind: .echoReply(identifier: 0x1234, sequence: 0x0A0B), timeToLive: nil, length: reply.count))
        #expect(ICMPMessage.parse(wrappedInIPHeader(reply)) == ICMPMessage(kind: .echoReply(identifier: 0x1234, sequence: 0x0A0B), timeToLive: 64, length: reply.count))
        #expect(ICMPMessage.parse(wrappedInIPHeader(reply, options: 2))?.timeToLive == 64)
    }

    @Test("a router's report names the request it is about")
    func errors() {
        let original = ICMPMessage.Original(destination: target, identifier: 0x1234, sequence: 0x0A0B)
        let exceeded = icmpError(type: 11, quoting: request, to: target)
        #expect(ICMPMessage.parse(wrappedInIPHeader(exceeded)) == ICMPMessage(kind: .timeExceeded(original), timeToLive: 64, length: 36))
        #expect(ICMPMessage.parse(exceeded)?.kind == .timeExceeded(original))
        let unreachable = icmpError(type: 3, code: 1, quoting: request, to: target)
        #expect(ICMPMessage.parse(wrappedInIPHeader(unreachable))?.kind == .unreachable(original))
    }

    @Test("the bytes macOS really delivered for a request that ran out of time")
    func captured() {
        // From 10.20.0.1 about an echo request to 1.1.1.1 with sequence 0x65, sent with a time
        // to live of 1 over a datagram ICMP socket. The quoted header has its length (0x0021)
        // in the byte order of the Mac, so the router's checksum no longer fits these bytes.
        let datagram: [UInt8] = [
            0x45, 0xC0, 0x29, 0x00, 0xEF, 0xF4, 0x00, 0x00, 0x40, 0x01, 0x75, 0xCE, 0x0A, 0x14, 0x00, 0x01, 0x0A, 0x14, 0x00, 0x15,
            0x0B, 0x00, 0xF4, 0xFF, 0x00, 0x00, 0x00, 0x00,
            0x45, 0x00, 0x21, 0x00, 0x70, 0xB3, 0x00, 0x00, 0x01, 0x01, 0x3C, 0xFF, 0x0A, 0x14, 0x00, 0x15, 0x01, 0x01, 0x01, 0x01,
            0x08, 0x00, 0xA0, 0x91, 0x12, 0x34, 0x00, 0x65, 0x70, 0x72, 0x6F, 0x62, 0x65,
        ]
        let message = ICMPMessage.parse(datagram)
        #expect(message?.kind == .timeExceeded(ICMPMessage.Original(destination: IPv4Address(1, 1, 1, 1), identifier: 0x1234, sequence: 0x65)))
        #expect(message?.timeToLive == 64)
    }

    @Test("anything else is refused")
    func refused() {
        // An echo request, as this Mac hears its own on the loopback address.
        #expect(ICMPMessage.parse(request) == nil)
        // A reply with a damaged checksum.
        var damaged = SeineKitTests.echoReply(to: request)
        damaged[10] ^= 0xFF
        #expect(ICMPMessage.parse(damaged) == nil)
        #expect(ICMPMessage.parse(wrappedInIPHeader(damaged)) == nil)
        // A report about a packet that was not an echo request: UDP inside.
        var foreign = icmpError(type: 11, quoting: request, to: target)
        foreign[8 + 9] = 17
        #expect(ICMPMessage.parse(foreign) == nil)
        // Another protocol in the outer header.
        var udp = wrappedInIPHeader(icmpError(type: 11, quoting: request, to: target))
        udp[9] = 17
        #expect(ICMPMessage.parse(udp) == nil)
        #expect(ICMPMessage.parse([]) == nil)
    }

    @Test("cut off anywhere, or filled with noise, it never reads past the end")
    func malformed() {
        let whole = wrappedInIPHeader(icmpError(type: 11, quoting: request, to: target))
        for length in 0..<whole.count {
            #expect(ICMPMessage.parse(Array(whole.prefix(length))) == nil)
        }
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<2000 {
            var noise = (0..<Int.random(in: 0...80, using: &generator)).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
            // Half of them start like an IP header, so the deeper paths are reached too.
            if !noise.isEmpty, Bool.random(using: &generator) { noise[0] = 0x45 }
            _ = ICMPMessage.parse(noise)
        }
    }
}
