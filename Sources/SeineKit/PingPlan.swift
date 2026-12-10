/// What became of the ping to one host.
enum PingOutcome: Equatable, Sendable {
    case reply(IPv4Address, roundTrip: Duration)
    /// No reply to any attempt.
    case timeout(IPv4Address)
}

/// Decides which echo request goes out when, and which reply answers which request.
///
/// A pure state machine: it never sleeps and never touches a socket. The caller asks it at a
/// steady beat what to send (`tick`) and tells it what came in (`receive`). That keeps the
/// pacing, retry and matching rules testable without a network or a clock.
struct PingPlan: Sendable {
    typealias Instant = ContinuousClock.Instant

    struct Send: Equatable, Sendable {
        let address: IPv4Address
        let sequence: UInt16
    }

    /// What one beat asks of the caller.
    struct Step: Equatable, Sendable {
        /// The requests to send now.
        var sends: [Send] = []
        /// The hosts that are now given up on.
        var timedOut: [IPv4Address] = []
        /// Every host has replied or timed out.
        var isFinished = false
    }

    private struct Probe {
        var attempts: Int
        /// The latest request is still under way: not answered and not expired.
        var isWaiting = false
        /// Every request sent to the host, so a late reply to an earlier attempt still counts
        /// and gets its own round-trip time.
        var sent: [(sequence: UInt16, at: Instant)]
    }

    private struct Flight {
        let address: IPv4Address
        let attempt: Int
        let at: Instant
    }

    private let hosts: [IPv4Address]
    private let timeout: Duration
    private let attemptsPerHost: Int
    private let sendsPerTick: Int
    private let maximumWaiting: Int

    private var nextHost = 0
    private var nextSequence: UInt16
    /// The hosts that still wait for a reply.
    private var probes: [IPv4Address: Probe] = [:]
    /// The requests under way, oldest first. All share one timeout, so the oldest expires first.
    private var flights: ArraySlice<Flight> = []
    /// The hosts whose last request expired and that get another one.
    private var retries: ArraySlice<IPv4Address> = []
    /// The number of requests that wait for their answer right now.
    private(set) var waitingCount = 0

    /// - Parameters:
    ///   - retries: Extra requests for a host that stays silent. Zero means one request.
    ///   - sendsPerTick: The most requests one beat may ask for. With the beat's length this
    ///     sets the send rate.
    ///   - maximumWaiting: The most requests that may wait for their answer at the same time.
    ///     When that many are under way, the next goes out only after one was answered or
    ///     expired.
    init(hosts: [IPv4Address], timeout: Duration, retries: Int, sendsPerTick: Int, firstSequence: UInt16 = 0, maximumWaiting: Int = .max) {
        self.maximumWaiting = max(1, maximumWaiting)
        self.hosts = hosts
        self.timeout = timeout
        attemptsPerHost = 1 + max(0, retries)
        self.sendsPerTick = max(1, sendsPerTick)
        nextSequence = firstSequence
    }

    /// One beat: expires what waited long enough, then hands out the next requests, retries
    /// before hosts that were not tried yet.
    mutating func tick(at now: Instant) -> Step {
        var step = Step()
        while let flight = flights.first, flight.at + timeout <= now {
            flights.removeFirst()
            // Skip a request the host has answered, or that a later attempt replaced.
            guard let probe = probes[flight.address], probe.attempts == flight.attempt else { continue }
            waitingCount -= 1
            if probe.attempts < attemptsPerHost {
                probes[flight.address]?.isWaiting = false
                retries.append(flight.address)
            } else {
                probes[flight.address] = nil
                step.timedOut.append(flight.address)
            }
        }

        while step.sends.count < sendsPerTick, waitingCount < maximumWaiting {
            let address: IPv4Address
            if let retry = retries.popFirst() {
                // The reply may have come in while the host stood in line for its retry.
                guard probes[retry] != nil else { continue }
                address = retry
            } else if nextHost < hosts.count {
                address = hosts[nextHost]
                nextHost += 1
            } else {
                break
            }
            let sequence = nextSequence
            nextSequence &+= 1
            var probe = probes[address] ?? Probe(attempts: 0, sent: [])
            probe.attempts += 1
            probe.isWaiting = true
            waitingCount += 1
            probe.sent.append((sequence, now))
            probes[address] = probe
            flights.append(Flight(address: address, attempt: probe.attempts, at: now))
            step.sends.append(Send(address: address, sequence: sequence))
        }

        step.isFinished = nextHost >= hosts.count && retries.isEmpty && probes.isEmpty
        return step
    }

    /// Takes an echo reply. Returns the round-trip time when it answers a request that is still
    /// open: one sent to that address with that sequence number. Nil for anything else, such as
    /// a reply meant for another program or a second reply from the same host.
    mutating func receive(from address: IPv4Address, sequence: UInt16, at now: Instant) -> Duration? {
        guard let probe = probes[address], let request = probe.sent.first(where: { $0.sequence == sequence }) else {
            return nil
        }
        probes[address] = nil
        // A host that stood in line for its retry had no request under way any more.
        if probe.isWaiting { waitingCount -= 1 }
        return request.at.duration(to: now)
    }
}
