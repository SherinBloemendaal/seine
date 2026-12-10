/// How a port scan of one device behaves.
public struct PortScanOptions: Hashable, Sendable {
    /// How long to wait for one port to accept the connection.
    public var timeout: Duration
    /// The most connections tried at the same time. Modest, because cheap devices stall or
    /// reset when many connections arrive at once.
    public var concurrency: Int
    /// The least time between two progress events. Every open port is reported at once and
    /// the last progress event always arrives; only the steps in between are thinned out, so
    /// that a scan of all 65,535 ports does not flood its reader.
    public var progressInterval: Duration

    public init(timeout: Duration = .seconds(1), concurrency: Int = 32, progressInterval: Duration = .milliseconds(50)) {
        self.timeout = timeout
        self.concurrency = concurrency
        self.progressInterval = progressInterval
    }
}

/// What a port scan reports while it runs.
public enum PortScanEvent: Hashable, Sendable {
    /// The scan has begun and will try this many ports.
    case started(total: Int)
    /// This many ports have been tried so far.
    case progress(done: Int, total: Int)
    /// This port accepts connections.
    case open(PortService)
    /// Every port has been tried. `open` is sorted by port number. The last event; a scan
    /// that is cancelled ends without it.
    case finished(open: [PortService], scanned: Int, duration: Duration)
}

/// Finds out which TCP ports of one device accept connections, and tells about each open
/// port as soon as it is found.
///
///     for await event in PortScanner().scan(address, ports: .range(1...1024)) { ... }
///
/// To stop, cancel the task that reads the stream (or stop reading and drop it). All
/// connections that are still being tried are then closed.
public struct PortScanner: Sendable {
    private let prober: any PortProbing

    public init() {
        self.init(prober: SocketPortProber())
    }

    init(prober: any PortProbing) {
        self.prober = prober
    }

    /// Starts a scan of `target`. The stream ends after `.finished`, or without it when the
    /// scan is cancelled.
    public func scan(_ target: IPv4Address, ports: PortSelection, options: PortScanOptions = PortScanOptions()) -> AsyncStream<PortScanEvent> {
        let (stream, events) = AsyncStream.makeStream(of: PortScanEvent.self)
        let prober = prober
        let task = Task {
            defer { events.finish() }
            let started = ContinuousClock.now
            let ports = ports.ports
            let tally = PortTally(total: ports.count, progressInterval: options.progressInterval, events: events)
            events.yield(.started(total: ports.count))
            await forEachConcurrently(ports, limit: options.concurrency) { port in
                let isOpen = await prober.isOpen(target, port: port, timeout: options.timeout)
                // A probe that was cut short says nothing about its port.
                guard !Task.isCancelled else { return }
                await tally.record(port, isOpen: isOpen)
            }
            guard !Task.isCancelled else { return }
            events.yield(.finished(open: await tally.open, scanned: ports.count, duration: started.duration(to: .now)))
        }
        events.onTermination = { _ in task.cancel() }
        return stream
    }
}

/// Keeps count of a port scan and reports as it goes.
private actor PortTally {
    private let total: Int
    private let progressInterval: Duration
    private let events: AsyncStream<PortScanEvent>.Continuation
    private var done = 0
    private var found: [PortService] = []
    private var lastProgress: ContinuousClock.Instant?

    init(total: Int, progressInterval: Duration, events: AsyncStream<PortScanEvent>.Continuation) {
        self.total = total
        self.progressInterval = progressInterval
        self.events = events
    }

    /// The open ports so far, sorted by port number.
    var open: [PortService] {
        found.sorted { $0.port < $1.port }
    }

    func record(_ port: UInt16, isOpen: Bool) {
        done += 1
        if isOpen {
            let service = PortService(port: port)
            found.append(service)
            events.yield(.open(service))
        }
        let now = ContinuousClock.now
        guard done == total || lastProgress.map({ $0 + progressInterval <= now }) ?? true else { return }
        lastProgress = now
        events.yield(.progress(done: done, total: total))
    }
}
