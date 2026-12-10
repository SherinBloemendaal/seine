import Darwin
import Testing
@testable import SeineKit

@Suite("The answers of one hop")
struct TraceHopProbeTests {
    let start = ContinuousClock.now
    let target = IPv4Address(93, 184, 216, 34)
    let router = IPv4Address(10, 0, 0, 1)

    func at(_ milliseconds: Int) -> ContinuousClock.Instant {
        start + .milliseconds(milliseconds)
    }

    func exceeded(_ sequence: UInt16, to destination: IPv4Address? = nil, identifier: UInt16 = 77) -> ICMPMessage {
        ICMPMessage(kind: .timeExceeded(.init(destination: destination ?? target, identifier: identifier, sequence: sequence)), timeToLive: 64, length: 36)
    }

    func hopProbe(ttl: Int, sequences: [UInt16]) -> TraceHopProbe {
        TraceHopProbe(ttl: ttl, target: target, identifier: 77, sequences: sequences, sentAt: at(0))
    }

    @Test("each answer lands on its own request, with its own round trip")
    func matching() {
        var probe = hopProbe(ttl: 4, sequences: [10, 11, 12])
        #expect(probe.hop == TraceHop(ttl: 4, address: nil, roundTripTimes: [nil, nil, nil], reachedTarget: false))
        #expect(probe.receive(exceeded(12), from: router, at: at(9)) == true)
        #expect(probe.receive(exceeded(10), from: IPv4Address(10, 0, 0, 2), at: at(14)) == true)
        #expect(!probe.isComplete)
        // The first request that was answered names the hop, not the first answer in time.
        #expect(probe.hop == TraceHop(ttl: 4, address: IPv4Address(10, 0, 0, 2), roundTripTimes: [.milliseconds(14), nil, .milliseconds(9)], reachedTarget: false))
        #expect(probe.receive(exceeded(11), from: router, at: at(20)) == true)
        #expect(probe.isComplete)
        #expect(!probe.reachedTarget)
        #expect(!probe.isDeadEnd)
    }

    @Test("what does not answer a request of this hop is left alone")
    func ignored() {
        var probe = hopProbe(ttl: 2, sequences: [10, 11])
        // Another sequence number, such as a late answer about an earlier hop.
        #expect(probe.receive(exceeded(9), from: router, at: at(5)) == false)
        // About a packet to another host: another program's trace.
        #expect(probe.receive(exceeded(10, to: IPv4Address(8, 8, 8, 8)), from: router, at: at(5)) == false)
        // With another identifier: another trace of the same host that runs at the same time.
        #expect(probe.receive(exceeded(10, identifier: 78), from: router, at: at(5)) == false)
        #expect(probe.receive(ICMPMessage(kind: .echoReply(identifier: 78, sequence: 10), timeToLive: 64, length: 29), from: target, at: at(5)) == false)
        // An echo reply from someone who is not the target.
        #expect(probe.receive(ICMPMessage(kind: .echoReply(identifier: 77, sequence: 10), timeToLive: 64, length: 29), from: router, at: at(5)) == false)
        #expect(probe.receive(exceeded(10), from: router, at: at(6)) == true)
        // The same answer twice.
        #expect(probe.receive(exceeded(10), from: router, at: at(7)) == false)
        #expect(probe.hop.roundTripTimes == [.milliseconds(6), nil])
    }

    @Test("the target's own answer ends the trace, a report of no way through ends it unreached")
    func endings() {
        var arrived = hopProbe(ttl: 7, sequences: [1])
        #expect(arrived.receive(ICMPMessage(kind: .echoReply(identifier: 77, sequence: 1), timeToLive: 52, length: 29), from: target, at: at(30)) == true)
        #expect(arrived.reachedTarget)
        #expect(arrived.hop == TraceHop(ttl: 7, address: target, roundTripTimes: [.milliseconds(30)], reachedTarget: true))

        var blocked = hopProbe(ttl: 3, sequences: [1])
        #expect(blocked.receive(ICMPMessage(kind: .unreachable(.init(destination: target, identifier: 77, sequence: 1)), timeToLive: 62, length: 36), from: router, at: at(4)) == true)
        #expect(blocked.isDeadEnd)
        #expect(!blocked.reachedTarget)
        #expect(blocked.hop.address == router)
    }
}

@Suite("A traceroute over a fake route")
struct TracerouteTests {
    let target = IPv4Address(93, 184, 216, 34)
    let first = IPv4Address(10, 0, 0, 1)
    let third = IPv4Address(62, 45, 0, 9)

    func options(maxHops: Int = 30, probes: Int = 3, resolves: Bool = false) -> TraceOptions {
        TraceOptions(maxHops: maxHops, probesPerHop: probes, timeout: .milliseconds(40), resolvesHostnames: resolves, hostnameTimeout: .milliseconds(200))
    }

    func hops(_ events: [TraceEvent]) -> [TraceHop] {
        events.compactMap { if case let .hop(hop) = $0 { hop } else { nil } }
    }

    @Test("reports every hop in order, silent ones included, and ends at the target")
    func wholeRoute() async {
        let socket = FakeTraceSocket(route: [first, nil, third], target: target)
        let tracer = Traceroute(sockets: FakeTraceSockets(socket: socket), hostnames: FakeHostnames())
        let events = await all(tracer.trace(to: target, options: options()))

        let found = hops(events)
        #expect(found.map(\.ttl) == [1, 2, 3, 4])
        #expect(found.map(\.address) == [first, nil, third, target])
        #expect(found.map(\.reachedTarget) == [false, false, false, true])
        #expect(found.map(\.hostname) == [nil, nil, nil, nil])
        for hop in found {
            #expect(hop.roundTripTimes.count == 3)
            if hop.address == nil {
                #expect(hop.roundTripTimes == [nil, nil, nil])
            } else {
                #expect(hop.roundTripTimes.allSatisfy { $0.map { $0 >= .zero && $0 < .milliseconds(40) } ?? false })
            }
        }
        #expect(events.last == .finished(reached: true))
        #expect(events.count == 5)

        // Three requests per hop, each hop with its own time to live, every one its own number.
        #expect(socket.sent.map(\.timeToLive) == [1, 1, 1, 2, 2, 2, 3, 3, 3, 4, 4, 4])
        #expect(socket.sent.allSatisfy { $0.address == target })
        #expect(Set(socket.sent.map(\.sequence)).count == 12)
        #expect(await eventually { socket.isClosed })
    }

    @Test("the names of the routers arrive as updates, before the trace says it is finished")
    func hostnames() async {
        let socket = FakeTraceSocket(route: [first, nil, third], target: target)
        let names = FakeHostnames(names: [first: "router.lan", target: "example.org"], delay: .milliseconds(20))
        let tracer = Traceroute(sockets: FakeTraceSockets(socket: socket), hostnames: names)
        let events = await all(tracer.trace(to: target, options: options(probes: 1, resolves: true)))

        #expect(hops(events).map(\.hostname) == [nil, nil, nil, nil])
        let updates = events.compactMap { if case let .hopUpdated(hop) = $0 { hop } else { nil } }
        #expect(Set(updates) == [
            TraceHop(ttl: 1, address: first, hostname: "router.lan", roundTripTimes: updates.first { $0.ttl == 1 }?.roundTripTimes ?? [], reachedTarget: false),
            TraceHop(ttl: 4, address: target, hostname: "example.org", roundTripTimes: updates.first { $0.ttl == 4 }?.roundTripTimes ?? [], reachedTarget: true),
        ])
        #expect(updates.allSatisfy { $0.roundTripTimes.count == 1 && $0.roundTripTimes[0] != nil })
        // Every update comes after its hop, and the end after everything.
        for update in updates {
            let reported = events.firstIndex(of: .hop(TraceHop(ttl: update.ttl, address: update.address, roundTripTimes: update.roundTripTimes, reachedTarget: update.reachedTarget)))
            let renamed = events.firstIndex(of: .hopUpdated(update))
            #expect(reported != nil && renamed != nil && (reported ?? 0) < (renamed ?? 0))
        }
        #expect(events.last == .finished(reached: true))
        // Only hops that answered are looked up: three of the four.
        #expect(names.inFlight.total == 3)
    }

    @Test("a route longer than the limit ends unreached")
    func tooLong() async {
        let socket = FakeTraceSocket(route: [first, first, first, first, first], target: target)
        let tracer = Traceroute(sockets: FakeTraceSockets(socket: socket), hostnames: FakeHostnames())
        let events = await all(tracer.trace(to: target, options: options(maxHops: 3, probes: 2)))
        #expect(hops(events).map(\.ttl) == [1, 2, 3])
        #expect(events.last == .finished(reached: false))
        #expect(socket.sent.count == 6)
    }

    @Test("a target that never answers: silent hops up to the limit")
    func silentTarget() async {
        let socket = FakeTraceSocket(route: [first], target: target, targetAnswers: false)
        let tracer = Traceroute(sockets: FakeTraceSockets(socket: socket), hostnames: FakeHostnames())
        let events = await all(tracer.trace(to: target, options: options(maxHops: 4, probes: 1)))
        #expect(hops(events).map(\.address) == [first, nil, nil, nil])
        #expect(events.last == .finished(reached: false))
    }

    @Test("a router that says there is no way through ends the trace there")
    func deadEnd() async {
        let socket = FakeTraceSocket(route: [first, third, third], target: target, deadEnd: 2)
        let tracer = Traceroute(sockets: FakeTraceSockets(socket: socket), hostnames: FakeHostnames())
        let events = await all(tracer.trace(to: target, options: options()))
        #expect(hops(events).map(\.address) == [first, third])
        #expect(events.last == .finished(reached: false))
        #expect(socket.sent.map(\.timeToLive).max() == 2)
    }

    @Test("nonsense settings are read as the nearest sane ones")
    func nonsense() async {
        let socket = FakeTraceSocket(route: [first, first], target: target)
        let tracer = Traceroute(sockets: FakeTraceSockets(socket: socket), hostnames: FakeHostnames())
        let events = await all(tracer.trace(to: target, options: options(maxHops: 0, probes: -1)))
        #expect(hops(events).map(\.roundTripTimes.count) == [1])
        #expect(events.last == .finished(reached: false))
    }

    @Test("stopping the reader ends the trace and closes the socket")
    func stopped() async {
        let socket = FakeTraceSocket(route: [first, nil, nil], target: target)
        let names = FakeHostnames(names: [first: "router.lan"], delay: .seconds(60))
        let tracer = Traceroute(sockets: FakeTraceSockets(socket: socket), hostnames: names)
        let slow = TraceOptions(maxHops: 30, probesPerHop: 3, timeout: .seconds(60), resolvesHostnames: true, hostnameTimeout: .seconds(60))
        let stream = tracer.trace(to: target, options: slow)
        let reading = Task { await all(stream) }
        // The trace now waits a minute for the second hop, and a name lookup is under way.
        #expect(await eventually { socket.sent.count == 6 && names.inFlight.now == 1 })
        let cancelled = ContinuousClock.now
        reading.cancel()
        let events = await reading.value
        #expect(hops(events).map(\.ttl) == [1])
        #expect(events.count == 1)
        #expect(cancelled.duration(to: .now) < .seconds(1))
        #expect(await eventually { socket.isClosed && names.inFlight.now == 0 })
        #expect(socket.sent.count == 6)
    }

    @Test("an environment that forbids the socket fails the trace")
    func forbidden() async {
        let tracer = Traceroute(sockets: FakeTraceSockets(socket: nil), hostnames: FakeHostnames())
        #expect(await all(tracer.trace(to: target)) == [.failed(.socketUnavailable(code: EPERM))])
    }
}
