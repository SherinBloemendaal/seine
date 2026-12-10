/// How a traceroute behaves.
public struct TraceOptions: Hashable, Sendable {
    /// The most routers the trace looks past, 1 to 255. A route that is longer ends unreached.
    public var maxHops: Int
    /// How many requests each hop gets, 1 to 10. Each gives its own round-trip time.
    public var probesPerHop: Int
    /// How long to wait for the answers of one hop.
    public var timeout: Duration
    /// Whether the name of every router is looked up. The names arrive later, as updates.
    public var resolvesHostnames: Bool
    /// How long one name lookup may take.
    public var hostnameTimeout: Duration

    public init(
        maxHops: Int = 30,
        probesPerHop: Int = 3,
        timeout: Duration = .seconds(2),
        resolvesHostnames: Bool = true,
        hostnameTimeout: Duration = .seconds(2)
    ) {
        self.maxHops = maxHops
        self.probesPerHop = probesPerHop
        self.timeout = timeout
        self.resolvesHostnames = resolvesHostnames
        self.hostnameTimeout = hostnameTimeout
    }
}

/// One step on the way to the target: the router that is that many steps away, or the target
/// itself.
public struct TraceHop: Identifiable, Hashable, Sendable {
    /// How many steps away this hop is. The first router is 1.
    public var ttl: Int
    /// Who answered. Nil when nobody did: many routers stay silent. When the requests of one
    /// hop took different roads and different routers answered, this is the first of them.
    public var address: IPv4Address?
    /// The name of `address` from reverse DNS. Nil until it is found, and for good when there
    /// is none.
    public var hostname: String?
    /// One entry per request, in the order they were sent. Nil for a request without answer.
    public var roundTripTimes: [Duration?]
    /// The answer came from the target itself: the trace ends here.
    public var reachedTarget: Bool

    public var id: Int { ttl }

    public init(ttl: Int, address: IPv4Address?, hostname: String? = nil, roundTripTimes: [Duration?], reachedTarget: Bool) {
        self.ttl = ttl
        self.address = address
        self.hostname = hostname
        self.roundTripTimes = roundTripTimes
        self.reachedTarget = reachedTarget
    }
}

/// What a traceroute reports while it runs.
public enum TraceEvent: Hashable, Sendable {
    /// The next hop is known: every request for it was answered or given up on. Hops arrive in
    /// order, starting at 1.
    case hop(TraceHop)
    /// The name of a hop that was reported before has been found. The value is the whole hop.
    case hopUpdated(TraceHop)
    /// The trace ran to its end. `reached` tells whether the target itself answered. The last
    /// event; a trace that is cancelled ends without it.
    case finished(reached: Bool)
    /// The trace could not run. The last event.
    case failed(TraceError)
}

/// Why a traceroute could not run.
public enum TraceError: Error, Hashable, Sendable {
    /// The system does not allow the ICMP socket. `code` is the `errno` value, for example
    /// `EPERM` in a sandbox without network access.
    case socketUnavailable(code: Int32)
}

/// The socket the requests of one trace go out on: an ICMP socket whose packets can be told
/// how many routers they may pass. A protocol so a trace can be tested against a route that
/// only exists in memory.
protocol TraceSocket: Sendable {
    /// Everything the socket receives. Ends when the socket is closed. For one reader.
    var incoming: AsyncStream<PingDatagram> { get }

    /// Sends one packet that may pass at most `timeToLive` routers. Never blocks; a packet
    /// that cannot be sent is dropped.
    func send(_ packet: [UInt8], to address: IPv4Address, timeToLive: Int)

    /// Stops receiving and gives the socket back to the system. Safe to call more than once.
    func close()
}

/// Opens the socket for a trace.
protocol TraceSocketProviding: Sendable {
    func open() throws(SocketError) -> any TraceSocket
}

extension ICMPSocket: TraceSocket {}

/// Opens the real socket.
struct SystemTraceSockets: TraceSocketProviding {
    func open() throws(SocketError) -> any TraceSocket {
        try ICMPSocket()
    }
}

/// Finds the routers between this Mac and a host, one step at a time.
///
///     for await event in Traceroute().trace(to: address) { ... }
///
/// It works without special rights. Echo requests go out over the same kind of ICMP socket
/// ping uses, with a time to live of 1, then 2, and so on. The router at which a request runs
/// out of time reports that back, and macOS delivers those reports to the socket that sent
/// the request. The answer of the target itself ends the trace.
///
/// To stop, cancel the task that reads the stream (or stop reading and drop it). The trace
/// then ends and its socket is closed.
public struct Traceroute: Sendable {
    private let sockets: any TraceSocketProviding
    private let hostnames: any HostnameResolving

    public init() {
        self.init(sockets: SystemTraceSockets(), hostnames: ReverseDNS())
    }

    init(sockets: any TraceSocketProviding, hostnames: any HostnameResolving) {
        self.sockets = sockets
        self.hostnames = hostnames
    }

    /// Starts a trace to `target`. The stream ends after `.finished` or `.failed`, or without
    /// either when the trace is cancelled.
    public func trace(to target: IPv4Address, options: TraceOptions = TraceOptions()) -> AsyncStream<TraceEvent> {
        let (stream, events) = AsyncStream.makeStream(of: TraceEvent.self)
        let (sockets, hostnames) = (sockets, hostnames)
        let task = Task {
            defer { events.finish() }
            let socket: any TraceSocket
            do throws(SocketError) {
                socket = try sockets.open()
            } catch {
                events.yield(.failed(.socketUnavailable(code: error.code)))
                return
            }
            defer { socket.close() }
            await TraceRun(target: target, options: options, socket: socket, hostnames: hostnames, events: events).run()
        }
        events.onTermination = { _ in task.cancel() }
        return stream
    }
}

/// Keeps the books of the hop that is being probed: which request is which, and what came
/// back for each.
///
/// A pure value: it never sleeps and never touches a socket, so the matching rules can be
/// tested without a network or a clock.
struct TraceHopProbe: Sendable {
    typealias Instant = ContinuousClock.Instant

    let ttl: Int
    private let target: IPv4Address
    /// The identifier every request of this trace carries. An answer about another one
    /// belongs to another program, or to another trace of the same host.
    private let identifier: UInt16
    private let sentAt: Instant
    /// The sequence number of each request, in the order they were sent.
    private let sequences: [UInt16]
    private var answers: [(address: IPv4Address, roundTrip: Duration)?]
    private(set) var reachedTarget = false
    /// Someone said the target cannot be reached from here: looking further is pointless.
    private(set) var isDeadEnd = false

    init(ttl: Int, target: IPv4Address, identifier: UInt16, sequences: [UInt16], sentAt: Instant) {
        self.ttl = ttl
        self.target = target
        self.identifier = identifier
        self.sequences = sequences
        self.sentAt = sentAt
        answers = Array(repeating: nil, count: sequences.count)
    }

    /// Every request has its answer.
    var isComplete: Bool {
        answers.allSatisfy { $0 != nil }
    }

    /// Takes one ICMP message. True when it answers a request of this hop that had no answer
    /// yet. Everything else is left alone: a message about another program's packets, about
    /// another trace, about an earlier hop, a second answer to the same request.
    mutating func receive(_ message: ICMPMessage, from source: IPv4Address, at now: Instant) -> Bool {
        let sequence: UInt16
        switch message.kind {
        case let .echoReply(answered, number):
            // Only the target answers an echo request.
            guard source == target, answered == identifier else { return false }
            sequence = number
        case let .timeExceeded(original), let .unreachable(original):
            guard original.destination == target, original.identifier == identifier else { return false }
            sequence = original.sequence
        }
        guard let index = sequences.firstIndex(of: sequence), answers[index] == nil else { return false }
        answers[index] = (source, sentAt.duration(to: now))
        switch message.kind {
        case .echoReply: reachedTarget = true
        case .unreachable: isDeadEnd = true
        case .timeExceeded: break
        }
        return true
    }

    /// The hop as it stands: complete, or with nil for every request that is still open.
    var hop: TraceHop {
        TraceHop(
            ttl: ttl,
            address: answers.compactMap { $0?.address }.first,
            roundTripTimes: answers.map { $0?.roundTrip },
            reachedTarget: reachedTarget
        )
    }
}

/// One trace from start to end.
private actor TraceRun {
    private let target: IPv4Address
    private let options: TraceOptions
    private let socket: any TraceSocket
    private let hostnames: any HostnameResolving
    private let events: AsyncStream<TraceEvent>.Continuation
    private let identifier = UInt16.random(in: .min ... .max)
    private var nextSequence = UInt16.random(in: .min ... .max)
    private let snooze = Snooze()

    /// The hop whose answers are being waited for.
    private var current: TraceHopProbe?
    /// The hops that were reported, so a name that arrives later can be added to the right one.
    private var reported: [Int: TraceHop] = [:]

    init(
        target: IPv4Address,
        options: TraceOptions,
        socket: any TraceSocket,
        hostnames: any HostnameResolving,
        events: AsyncStream<TraceEvent>.Continuation
    ) {
        self.target = target
        self.options = options
        self.socket = socket
        self.hostnames = hostnames
        self.events = events
    }

    /// Runs until the target answers, the hops run out, or the task is cancelled.
    func run() async {
        let reached = await withTaskGroup(of: Void.self) { group in
            let incoming = socket.incoming
            group.addTask {
                for await datagram in incoming { await self.accept(datagram) }
            }
            // The name lookups run next to the probing and are all waited for before the
            // trace says it is finished. Each has its own timeout.
            let reached = await withTaskGroup(of: Void.self) { lookups in
                for ttl in 1...min(max(options.maxHops, 1), 255) {
                    guard let answered = await ask(ttl) else { return false }
                    let hop = answered.hop
                    reported[ttl] = hop
                    events.yield(.hop(hop))
                    if options.resolvesHostnames, let address = hop.address {
                        lookups.addTask { await self.name(ttl, at: address) }
                    }
                    if answered.reachedTarget { return true }
                    if answered.isDeadEnd { return false }
                }
                return false
            }
            group.cancelAll()
            return reached
        }
        guard !Task.isCancelled else { return }
        events.yield(.finished(reached: reached))
    }

    /// Sends the requests of one hop and waits until all are answered or the timeout has
    /// passed. Nil when the task was cancelled meanwhile.
    ///
    /// The requests of a hop go out together. A router that answers does so within
    /// milliseconds either way; one that stays silent then costs one timeout, not one per
    /// request.
    private func ask(_ ttl: Int) async -> TraceHopProbe? {
        guard !Task.isCancelled else { return nil }
        let sequences = (0..<min(max(options.probesPerHop, 1), 10)).map { _ in
            defer { nextSequence &+= 1 }
            return nextSequence
        }
        let sentAt = ContinuousClock.now
        current = TraceHopProbe(ttl: ttl, target: target, identifier: identifier, sequences: sequences, sentAt: sentAt)
        for sequence in sequences {
            socket.send(ICMPEcho.request(identifier: identifier, sequence: sequence), to: target, timeToLive: ttl)
        }
        let deadline = sentAt + max(options.timeout, .milliseconds(1))
        while current?.isComplete == false, ContinuousClock.now < deadline, !Task.isCancelled {
            await snooze.sleep(until: deadline)
        }
        defer { current = nil }
        return Task.isCancelled ? nil : current
    }

    private func accept(_ datagram: PingDatagram) {
        guard let message = ICMPMessage.parse(datagram.bytes),
              current?.receive(message, from: datagram.source, at: datagram.receivedAt) == true
        else { return }
        // The last answer of a hop moves the trace on at once.
        if current?.isComplete == true { snooze.wake() }
    }

    /// Looks up the name of the router at one hop and reports the hop again when it has one.
    private func name(_ ttl: Int, at address: IPv4Address) async {
        guard let name = await hostnames.hostname(of: address, timeout: options.hostnameTimeout),
              !Task.isCancelled, var hop = reported[ttl]
        else { return }
        hop.hostname = name
        reported[ttl] = hop
        events.yield(.hopUpdated(hop))
    }
}
