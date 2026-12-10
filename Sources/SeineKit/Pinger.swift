/// How a continuous ping behaves.
public struct PingOptions: Hashable, Sendable {
    /// The most payload bytes one request carries. With the headers that fills one Ethernet
    /// frame exactly, so a request is never split up on the way.
    public static let maximumPayloadSize = 1472

    /// How many requests to send. Nil means: until the reader stops.
    public var count: Int?
    /// The time between two requests. Never less than a hundredth of a second.
    public var interval: Duration
    /// How long to wait for an answer before the request counts as lost.
    public var timeout: Duration
    /// The number of filler bytes in each request, 0 up to `maximumPayloadSize`. With the
    /// eight bytes of the ICMP header, the default gives the 64 bytes `ping` sends.
    public var payloadSize: Int

    public init(count: Int? = nil, interval: Duration = .seconds(1), timeout: Duration = .seconds(1), payloadSize: Int = 56) {
        self.count = count
        self.interval = interval
        self.timeout = timeout
        self.payloadSize = payloadSize
    }
}

/// What a continuous ping reports while it runs.
public enum PingEvent: Hashable, Sendable {
    /// The host answered request number `sequence` (the first is 0). `ttl` is the time to live
    /// the answer arrived with, nil when the system does not tell. `bytes` is the size of the
    /// answer: ICMP header and payload.
    case reply(sequence: Int, roundTripTime: Duration, ttl: Int?, bytes: Int)
    /// No answer to request number `sequence` within the timeout.
    case timeout(sequence: Int)
    /// All requests that were asked for are answered or lost. The last event. A ping without
    /// a count, or one that is cancelled, ends without it.
    case finished(PingStatistics)
    /// The ping could not run. The last event.
    case failed(PingError)
}

/// Why a ping could not run.
public enum PingError: Error, Hashable, Sendable {
    /// The system does not allow the ping socket. `code` is the `errno` value, for example
    /// `EPERM` in a sandbox without network access.
    case socketUnavailable(code: Int32)
}

/// Pings one host again and again and tells about every answer as it arrives.
///
///     for await event in Pinger().ping(address) { ... }
///
/// To stop, cancel the task that reads the stream (or stop reading and drop it). The ping
/// then ends and its socket is closed. Several pings can run at the same time, each with its
/// own stream and its own socket.
public struct Pinger: Sendable {
    private let sockets: any PingSocketProviding

    public init() {
        self.init(sockets: SystemPingSockets())
    }

    init(sockets: any PingSocketProviding) {
        self.sockets = sockets
    }

    /// Starts pinging `target`. The stream ends after `.finished` or `.failed`, or without
    /// either when the ping is cancelled.
    public func ping(_ target: IPv4Address, options: PingOptions = PingOptions()) -> AsyncStream<PingEvent> {
        let (stream, events) = AsyncStream.makeStream(of: PingEvent.self)
        let sockets = sockets
        // Tied to the stream, not to the caller's task, like a scan.
        let task = Task {
            defer { events.finish() }
            let socket: any PingSocket
            do throws(SocketError) {
                socket = try sockets.open()
            } catch {
                events.yield(.failed(.socketUnavailable(code: error.code)))
                return
            }
            defer { socket.close() }
            await PingRun(target: target, options: options, socket: socket, events: events).run()
        }
        events.onTermination = { _ in task.cancel() }
        return stream
    }
}

/// Decides when the next request of a continuous ping goes out, which answer belongs to which
/// request, and which requests are lost.
///
/// A pure state machine, like `PingPlan`: it never sleeps and never touches a socket. The
/// caller asks it what to do now (`tick`), tells it what came in (`receive`) and learns when
/// to ask again (`nextWake`).
struct PingSeries: Sendable {
    typealias Instant = ContinuousClock.Instant

    /// What one moment asks of the caller.
    struct Step: Equatable, Sendable {
        /// The number of the request to send now, if it is time for one.
        var send: Int?
        /// The requests that are now given up on, oldest first.
        var timedOut: [Int] = []
        /// Every request that was asked for is answered or lost.
        var isFinished = false
    }

    /// What a reply answers.
    struct Match: Equatable, Sendable {
        var sequence: Int
        var roundTrip: Duration
    }

    private let count: Int?
    private let interval: Duration
    private let timeout: Duration
    private let wireOffset: UInt16

    private var sent = 0
    /// When the next request is due. Nil before the first one, which goes out at once.
    private var nextSend: Instant?
    /// The requests that wait for their answer, oldest first. All share one timeout, so the
    /// oldest expires first.
    private var waiting: [(sequence: Int, at: Instant)] = []

    /// Nonsense settings are read as the nearest sane ones: a negative count as zero, an
    /// interval below a hundredth of a second as that, a timeout below a millisecond as that.
    ///
    /// - Parameter wireOffset: The sequence number the first request carries on the wire. A
    ///   random one keeps two pings of the same host from starting with the same numbers.
    init(count: Int?, interval: Duration, timeout: Duration, wireOffset: UInt16 = 0) {
        self.wireOffset = wireOffset
        self.count = count.map { max(0, $0) }
        self.interval = max(interval, .milliseconds(10))
        self.timeout = max(timeout, .milliseconds(1))
    }

    private var hasMoreToSend: Bool {
        count.map { sent < $0 } ?? true
    }

    /// Expires what waited long enough, then hands out the next request when it is due.
    mutating func tick(at now: Instant) -> Step {
        var step = Step()
        while let oldest = waiting.first, oldest.at + timeout <= now {
            waiting.removeFirst()
            step.timedOut.append(oldest.sequence)
        }
        if hasMoreToSend, nextSend.map({ $0 <= now }) ?? true {
            step.send = sent
            waiting.append((sent, now))
            sent += 1
            // Requests keep their rhythm: the next is due one interval after this one was
            // due, not after it was sent. A caller that fell far behind starts a new rhythm,
            // so a pause is never made up for with a burst.
            let due = nextSend.map { $0 + interval } ?? now + interval
            nextSend = due > now ? due : now + interval
        }
        step.isFinished = !hasMoreToSend && waiting.isEmpty
        return step
    }

    /// Takes an echo reply with the sequence number it carries on the wire. Returns the
    /// request it answers when that one still waits. Nil for anything else: a reply meant for
    /// another program, a second reply, a reply that comes after its request was given up on.
    mutating func receive(wireSequence: UInt16, at now: Instant) -> Match? {
        guard let index = waiting.firstIndex(where: { self.wireSequence($0.sequence) == wireSequence }) else {
            return nil
        }
        let request = waiting.remove(at: index)
        return Match(sequence: request.sequence, roundTrip: request.at.duration(to: now))
    }

    /// True when nothing is left to send and nothing waits. Also true before the first tick of
    /// a series with a count of zero.
    var isFinished: Bool {
        !hasMoreToSend && waiting.isEmpty
    }

    /// The moment the caller has to call `tick` again: the next send or the next expiry,
    /// whichever is first. Nil when the series is finished.
    var nextWake: Instant? {
        let send = hasMoreToSend ? nextSend : nil
        let expiry = waiting.first.map { $0.at + timeout }
        switch (send, expiry) {
        case let (send?, expiry?): return min(send, expiry)
        case let (send?, nil): return send
        case let (nil, expiry?): return expiry
        case (nil, nil): return nil
        }
    }

    /// A request's number as it goes over the wire: sixteen bits, counted on from the offset,
    /// so it starts over after 65,535.
    func wireSequence(_ sequence: Int) -> UInt16 {
        UInt16(truncatingIfNeeded: sequence) &+ wireOffset
    }
}

/// One continuous ping from start to end.
private actor PingRun {
    private var series: PingSeries
    private var statistics = PingStatistics()
    private let target: IPv4Address
    private let socket: any PingSocket
    private let events: AsyncStream<PingEvent>.Continuation
    private let identifier = UInt16.random(in: .min ... .max)
    private let payload: [UInt8]
    private let snooze = Snooze()

    init(target: IPv4Address, options: PingOptions, socket: any PingSocket, events: AsyncStream<PingEvent>.Continuation) {
        series = PingSeries(
            count: options.count,
            interval: options.interval,
            timeout: options.timeout,
            wireOffset: UInt16.random(in: .min ... .max)
        )
        self.target = target
        self.socket = socket
        self.events = events
        let size = min(max(options.payloadSize, 0), PingOptions.maximumPayloadSize)
        // The content means nothing. A counting pattern, as `ping` sends.
        payload = (0..<size).map { UInt8(truncatingIfNeeded: $0) }
    }

    /// Runs until every request is answered or lost, or the task is cancelled.
    func run() async {
        await withTaskGroup(of: Void.self) { group in
            let incoming = socket.incoming
            group.addTask {
                for await datagram in incoming { await self.accept(datagram) }
            }
            while !Task.isCancelled {
                advance()
                // Nothing left to wait for: the series is finished.
                guard let wake = series.nextWake else { break }
                await snooze.sleep(until: wake)
            }
            group.cancelAll()
        }
        guard !Task.isCancelled, series.isFinished else { return }
        events.yield(.finished(statistics))
    }

    /// One step of the series: reports what is lost and sends what is due.
    private func advance() {
        let step = series.tick(at: .now)
        for sequence in step.timedOut { report(.timeout(sequence: sequence)) }
        if let sequence = step.send {
            socket.send(ICMPEcho.request(identifier: identifier, sequence: series.wireSequence(sequence), payload: payload), to: target)
        }
    }

    /// Replies are matched on the sender's address, the identifier and the sequence number.
    /// The identifier keeps this ping apart from another one of the same host: the socket
    /// hears the answers to both.
    private func accept(_ datagram: PingDatagram) {
        guard datagram.source == target, let message = ICMPMessage.parse(datagram.bytes),
              case .echoReply(identifier, let wireSequence) = message.kind,
              let match = series.receive(wireSequence: wireSequence, at: datagram.receivedAt)
        else { return }
        report(.reply(sequence: match.sequence, roundTripTime: match.roundTrip, ttl: message.timeToLive, bytes: message.length))
        // The last answer ends the ping at once, without waiting out its timeout.
        if series.isFinished { snooze.wake() }
    }

    private func report(_ event: PingEvent) {
        statistics.record(event)
        events.yield(event)
    }
}
