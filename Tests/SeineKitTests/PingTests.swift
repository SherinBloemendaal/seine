import Synchronization
import Testing
@testable import SeineKit

@Suite("The ping plan")
struct PingPlanTests {
    let start = ContinuousClock.now
    let hosts = (1...5).map { IPv4Address(10, 0, 0, UInt8($0)) }

    func at(_ milliseconds: Int) -> ContinuousClock.Instant {
        start + .milliseconds(milliseconds)
    }

    @Test("requests go out at the bounded rate, each with its own sequence number")
    func pacing() {
        var plan = PingPlan(hosts: hosts, timeout: .seconds(1), retries: 0, sendsPerTick: 2, firstSequence: 100)
        let first = plan.tick(at: at(0))
        #expect(first.sends == [.init(address: hosts[0], sequence: 100), .init(address: hosts[1], sequence: 101)])
        #expect(first.timedOut.isEmpty)
        #expect(!first.isFinished)
        #expect(plan.tick(at: at(20)).sends == [.init(address: hosts[2], sequence: 102), .init(address: hosts[3], sequence: 103)])
        #expect(plan.tick(at: at(40)).sends == [.init(address: hosts[4], sequence: 104)])
        let idle = plan.tick(at: at(60))
        #expect(idle.sends.isEmpty)
        #expect(!idle.isFinished)
    }

    @Test("a reply is matched on address and sequence, and gives the round-trip time once")
    func matching() {
        var plan = PingPlan(hosts: hosts, timeout: .seconds(1), retries: 0, sendsPerTick: 5, firstSequence: 7)
        _ = plan.tick(at: at(0))
        // The right sequence from the wrong host, and the wrong sequence from the right host.
        #expect(plan.receive(from: hosts[1], sequence: 7, at: at(3)) == nil)
        #expect(plan.receive(from: hosts[0], sequence: 8, at: at(3)) == nil)
        // A host that was never asked.
        #expect(plan.receive(from: IPv4Address(10, 0, 0, 99), sequence: 7, at: at(3)) == nil)
        #expect(plan.receive(from: hosts[0], sequence: 7, at: at(12)) == .milliseconds(12))
        // The same reply a second time.
        #expect(plan.receive(from: hosts[0], sequence: 7, at: at(13)) == nil)
        #expect(plan.receive(from: hosts[4], sequence: 11, at: at(250)) == .milliseconds(250))
    }

    @Test("a silent host is retried and then given up on, an answering host is not")
    func retries() {
        var plan = PingPlan(hosts: Array(hosts.prefix(2)), timeout: .milliseconds(100), retries: 2, sendsPerTick: 10)
        #expect(plan.tick(at: at(0)).sends.map(\.address) == [hosts[0], hosts[1]])
        #expect(plan.receive(from: hosts[0], sequence: 0, at: at(5)) != nil)
        // Not yet expired.
        #expect(plan.tick(at: at(99)) == PingPlan.Step())
        // First retry of the silent host only.
        let second = plan.tick(at: at(100))
        #expect(second.sends == [.init(address: hosts[1], sequence: 2)])
        #expect(second.timedOut.isEmpty)
        // Second retry.
        #expect(plan.tick(at: at(200)).sends == [.init(address: hosts[1], sequence: 3)])
        // Three requests were the limit.
        let last = plan.tick(at: at(300))
        #expect(last.sends.isEmpty)
        #expect(last.timedOut == [hosts[1]])
        #expect(last.isFinished)
        // A reply that comes after that counts for nothing.
        #expect(plan.receive(from: hosts[1], sequence: 3, at: at(301)) == nil)
    }

    @Test("a late reply to an earlier request still counts, with that request's time")
    func lateReply() {
        var plan = PingPlan(hosts: [hosts[0]], timeout: .milliseconds(100), retries: 1, sendsPerTick: 1, firstSequence: 50)
        _ = plan.tick(at: at(0))
        #expect(plan.tick(at: at(100)).sends == [.init(address: hosts[0], sequence: 51)])
        #expect(plan.receive(from: hosts[0], sequence: 50, at: at(130)) == .milliseconds(130))
        let after = plan.tick(at: at(200))
        #expect(after.timedOut.isEmpty)
        #expect(after.isFinished)
    }

    @Test("a reply that arrives while the host waits for its retry cancels the retry")
    func replyBeforeRetry() {
        // One request per beat, so the second host's retry has to wait its turn.
        var plan = PingPlan(hosts: Array(hosts.prefix(2)), timeout: .milliseconds(100), retries: 1, sendsPerTick: 1)
        _ = plan.tick(at: at(0))
        _ = plan.tick(at: at(0))
        #expect(plan.tick(at: at(100)).sends.map(\.address) == [hosts[0]])
        #expect(plan.receive(from: hosts[1], sequence: 1, at: at(101)) != nil)
        #expect(plan.tick(at: at(102)).sends.isEmpty)
        #expect(plan.receive(from: hosts[0], sequence: 2, at: at(103)) != nil)
        #expect(plan.tick(at: at(104)).isFinished)
    }

    @Test("sequence numbers wrap around, and an empty plan is finished at once")
    func edges() {
        var plan = PingPlan(hosts: Array(hosts.prefix(2)), timeout: .seconds(1), retries: 0, sendsPerTick: 2, firstSequence: .max)
        #expect(plan.tick(at: at(0)).sends.map(\.sequence) == [.max, 0])
        var empty = PingPlan(hosts: [], timeout: .seconds(1), retries: 3, sendsPerTick: 4)
        #expect(empty.tick(at: at(0)).isFinished)
        // Nonsense settings are read as the nearest sane ones.
        var odd = PingPlan(hosts: [hosts[0]], timeout: .milliseconds(10), retries: -4, sendsPerTick: 0)
        #expect(odd.tick(at: at(0)).sends.count == 1)
        #expect(odd.tick(at: at(10)).timedOut == [hosts[0]])
    }
}

@Suite("The ping sweep")
struct PingSweepTests {
    let hosts = (1...30).map { IPv4Address(10, 0, 0, UInt8($0)) }

    func run(_ socket: FakePingSocket, retries: Int = 1) async -> [PingOutcome] {
        let outcomes = Mutex<[PingOutcome]>([])
        let sweep = PingSweep(hosts: hosts, socket: socket, timeout: .milliseconds(200), retries: retries, packetsPerSecond: 2000, beat: .milliseconds(5))
        await sweep.run { outcome in outcomes.withLock { $0.append(outcome) } }
        return outcomes.withLock { $0 }
    }

    @Test("every host is reported once: the ones that answer with a time, the rest as timed out", arguments: [true, false])
    func sweep(wrapsInIPHeader: Bool) async {
        let alive: Set = [hosts[0], hosts[9], hosts[29]]
        let socket = FakePingSocket(responders: alive, wrapsInIPHeader: wrapsInIPHeader)
        let outcomes = await run(socket)
        #expect(outcomes.count == hosts.count)
        var replied: Set<IPv4Address> = []
        var silent: Set<IPv4Address> = []
        for outcome in outcomes {
            switch outcome {
            case let .reply(address, roundTrip):
                #expect(replied.insert(address).inserted)
                #expect(roundTrip >= .zero && roundTrip < .seconds(1))
            case let .timeout(address):
                #expect(silent.insert(address).inserted)
            }
        }
        #expect(replied == alive)
        #expect(silent == Set(hosts).subtracting(alive))
        // One request for a host that answers, two for one that does not.
        #expect(socket.sent.count == alive.count + 2 * (hosts.count - alive.count))
        #expect(Set(socket.sent.map(\.sequence)).count == socket.sent.count)
    }

    @Test("a host that misses the first request answers the retry")
    func retry() async {
        let socket = FakePingSocket(responders: [hosts[3]], deaf: [hosts[3]: 1])
        let outcomes = await run(socket)
        #expect(outcomes.contains { if case .reply(hosts[3], _) = $0 { true } else { false } })
        #expect(socket.sent.count { $0.address == hosts[3] } == 2)
        // Without retries the same host is lost.
        let single = FakePingSocket(responders: [hosts[3]], deaf: [hosts[3]: 1])
        #expect(await run(single, retries: 0).contains(.timeout(hosts[3])))
    }

    @Test("cancelling the sweep ends it at once")
    func cancel() async {
        let socket = FakePingSocket(responders: [])
        let sweep = PingSweep(hosts: hosts, socket: socket, timeout: .seconds(60), retries: 3, packetsPerSecond: 100)
        let task = Task { await sweep.run { _ in } }
        #expect(await eventually { !socket.sent.isEmpty })
        let cancelled = ContinuousClock.now
        task.cancel()
        await task.value
        #expect(cancelled.duration(to: .now) < .seconds(2))
    }
}
