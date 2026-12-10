import Foundation
import Observation
import SeineKit

/// One echo request and what came of it.
struct PingSample: Identifiable, Hashable {
    var sequence: Int
    /// Nil when no answer came in time.
    var milliseconds: Double?
    var ttl: Int?
    var bytes = 0

    var id: Int { sequence }
}

/// How long a ping goes on.
enum PingMode: Hashable, CaseIterable, Identifiable {
    case continuous
    case count(Int)

    static let allCases: [PingMode] = [.continuous, .count(5), .count(10), .count(50), .count(100)]

    var id: Int {
        switch self {
        case .continuous: 0
        case let .count(count): count
        }
    }

    var title: String {
        switch self {
        case .continuous: L("Continuous")
        case let .count(count): String(format: L("%@ times"), Format.count(count))
        }
    }
}

/// A ping that keeps running while the user looks at another tab: the host, the samples of
/// the last minute and the totals.
@Observable
final class PingSession {
    /// How many samples are kept and drawn: one minute at one a second.
    static let window = 60

    var host = ""
    var mode = PingMode.continuous
    private(set) var isRunning = false
    private(set) var samples: [PingSample] = []
    private(set) var statistics = PingStatistics()
    private(set) var problem: String?
    /// The address that is pinged now; the host as typed can be a name.
    private(set) var target: IPv4Address?
    @ObservationIgnored private var task: Task<Void, Never>?

    /// Points the session at another host. A running ping stops and the results are cleared.
    func retarget(_ host: String) {
        guard host != self.host || target == nil else { return }
        stop()
        self.host = host
        clear()
    }

    private func clear() {
        samples = []
        statistics = PingStatistics()
        problem = nil
        target = nil
    }

    func start() {
        stop()
        clear()
        isRunning = true
        let typed = host
        var options = PingOptions()
        if case let .count(count) = mode { options.count = count }
        task = Task { [weak self] in
            defer { self?.finished() }
            let address: IPv4Address
            do throws(HostResolver.Failure) {
                address = try await HostResolver.resolve(typed)
            } catch {
                self?.problem = HostResolver.message(error)
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.target = address
            for await event in Pinger().ping(address, options: options) {
                guard !Task.isCancelled else { return }
                self.statistics.record(event)
                switch event {
                case let .reply(sequence, roundTripTime, ttl, bytes):
                    self.add(PingSample(sequence: sequence, milliseconds: Format.milliseconds(roundTripTime), ttl: ttl, bytes: bytes))
                case let .timeout(sequence):
                    self.add(PingSample(sequence: sequence))
                case .finished:
                    break
                case .failed:
                    self.problem = L("Seine could not send the ping. Check the connection and try again.")
                }
            }
        }
    }

    private func add(_ sample: PingSample) {
        samples.append(sample)
        if samples.count > Self.window { samples.removeFirst(samples.count - Self.window) }
    }

    private func finished() {
        guard !Task.isCancelled else { return }
        isRunning = false
        task = nil
    }

    func stop() {
        task?.cancel()
        task = nil
        isRunning = false
    }

    /// Nothing has answered yet, after at least a few tries.
    var hasNoAnswer: Bool {
        statistics.sent >= 3 && statistics.received == 0
    }
}

/// The lines of a ping log, as the Terminal writes them.
enum PingLog {
    static func line(_ sample: PingSample, address: String) -> String {
        guard let milliseconds = sample.milliseconds else {
            return String(format: L("Request timed out for icmp_seq=%@"), String(sample.sequence))
        }
        let time = Format.preciseTime(.milliseconds(milliseconds))
        guard let ttl = sample.ttl else {
            return String(format: L("%@ bytes from %@: seq=%@ time=%@"), String(sample.bytes), address, String(sample.sequence), time)
        }
        return String(format: L("%@ bytes from %@: seq=%@ ttl=%@ time=%@"), String(sample.bytes), address, String(sample.sequence), String(ttl), time)
    }
}

/// The ports a scan tries.
enum PortChoice: Hashable, CaseIterable, Identifiable {
    case common
    case wellKnown
    case all
    case custom

    var id: Self { self }

    var title: String {
        switch self {
        case .common: String(format: L("%@ common ports"), Format.count(PortSelection.common.ports.count))
        case .wellKnown: L("Ports 1 to 1,024")
        case .all: L("All 65,535 ports")
        case .custom: L("Custom ports")
        }
    }
}

/// The port scan of one device, kept while the user looks at another tab.
@Observable
final class PortScanSession {
    var choice = PortChoice.wellKnown
    /// The ports as typed for a custom scan: "22, 80, 8000-8100".
    var customText = ""
    private(set) var isRunning = false
    private(set) var target: IPv4Address?
    private(set) var open: [PortService] = []
    private(set) var done = 0
    private(set) var total = 0
    private(set) var startedAt: Date?
    /// Set when a scan ran to its end.
    private(set) var duration: Duration?
    /// The ports of the finished scan, to tell which well-known ones were closed.
    private(set) var scanned: Set<UInt16> = []
    private(set) var problem: String?
    @ObservationIgnored private var task: Task<Void, Never>?

    /// Clears the results when another device comes on screen.
    func retarget(_ address: IPv4Address) {
        guard address != target else { return }
        stop()
        target = address
        open = []
        done = 0
        total = 0
        duration = nil
        scanned = []
        problem = nil
    }

    private var selection: PortSelection? {
        switch choice {
        case .common: .common
        case .wellKnown: .range(1...1024)
        case .all: .range(1...65535)
        case .custom: try? PortSelection(customText)
        }
    }

    /// Scans the chosen ports. `finished` gets the open ports when the scan ran to its end.
    func start(on address: IPv4Address, finished: @escaping ([UInt16]) -> Void) {
        stop()
        target = address
        open = []
        done = 0
        duration = nil
        scanned = []
        problem = nil
        guard let selection else {
            problem = L("Type ports such as 22, 80 or 8000-8100.")
            return
        }
        let ports = selection.ports
        total = ports.count
        isRunning = true
        startedAt = .now
        task = Task { [weak self] in
            for await event in PortScanner().scan(address, ports: selection) {
                guard let self, !Task.isCancelled else { return }
                switch event {
                case let .started(total):
                    self.total = total
                case let .progress(done, total):
                    self.done = done
                    self.total = total
                case let .open(service):
                    self.open.append(service)
                    self.open.sort { $0.port < $1.port }
                case let .finished(open, scannedCount, duration):
                    self.open = open.sorted { $0.port < $1.port }
                    self.done = scannedCount
                    self.duration = duration
                    self.scanned = Set(ports)
                    self.isRunning = false
                    self.task = nil
                    finished(open.map(\.port).sorted())
                }
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        isRunning = false
    }

    /// The seconds the rest of the scan takes at the pace so far.
    func secondsLeft(now: Date) -> Int? {
        guard isRunning, let startedAt, done > 0, total > done else { return nil }
        let elapsed = now.timeIntervalSince(startedAt)
        guard elapsed > 0.3 else { return nil }
        return max(1, Int((elapsed / Double(done) * Double(total - done)).rounded()))
    }
}

/// What a set of open ports says about a device.
enum PortHint {
    static func guess(_ ports: [UInt16]) -> (title: String, reason: String)? {
        let open = Set(ports)
        if open.contains(554) {
            return (L("Probably an IP camera"), L("Port 554 (RTSP) is mostly used by cameras. Do you not recognise this device? Check your router."))
        }
        if open.contains(9100) || open.contains(631) || open.contains(515) {
            return (L("Probably a printer"), L("Ports 631, 515 and 9100 are used for printing."))
        }
        if open.contains(5000), open.contains(5001) {
            return (L("Probably a NAS"), L("Ports 5000 and 5001 are the web interface of many storage devices."))
        }
        if open.contains(3389) {
            return (L("Probably a Windows computer"), L("Port 3389 is Remote Desktop."))
        }
        if open.contains(62078) {
            return (L("Probably an iPhone or iPad"), L("Port 62078 is used to sync with a Mac."))
        }
        if open.contains(1883) || open.contains(8883) {
            return (L("Probably a smart home device"), L("Ports 1883 and 8883 (MQTT) are used by smart home devices."))
        }
        return nil
    }

    /// The address of the device's web interface, when a web port is open.
    static func webURL(_ address: IPv4Address, ports: [UInt16]) -> URL? {
        let open = Set(ports)
        if open.contains(80) { return URL(string: "http://\(address)") }
        if open.contains(443) { return URL(string: "https://\(address)") }
        for port: UInt16 in [8080, 8000, 5000, 8443, 5001] where open.contains(port) {
            return URL(string: "\(port == 8443 || port == 5001 ? "https" : "http")://\(address):\(port)")
        }
        return nil
    }
}

/// What to send to wake a device.
struct WakeRequest: Hashable {
    /// The known device this is for. Nil when the address was typed in the tool.
    var deviceID: String?
    var name: String?
    var mac: MACAddress
    /// Where the packet goes: a broadcast address, or the device itself.
    var destination: IPv4Address
    var port: UInt16 = 9
    var repeats = 3
    /// The address to ping until the device answers. Nil sends the packet and leaves it there.
    var waitsFor: IPv4Address?
}

/// A Wake-on-LAN packet that was sent, and the wait for the device to answer.
@Observable
final class WakeSession {
    enum State: Equatable {
        case sending
        /// Sent, without waiting for the device.
        case sent
        case waiting
        case awake(after: Duration, at: Date)
        case timedOut
        case failed
    }

    /// How long the device gets to come online.
    static let patience = Duration.seconds(120)

    let request: WakeRequest
    let startedAt: Date
    private(set) var state = State.sending
    private(set) var samples: [PingSample] = []
    @ObservationIgnored private var task: Task<Void, Never>?

    init(request: WakeRequest, startedAt: Date) {
        self.request = request
        self.startedAt = startedAt
    }

    /// `awake` gets the time of the first answer.
    func run(awake: @escaping (Duration) -> Void) {
        let request = request
        task = Task { [weak self] in
            do {
                try await WakeOnLAN.send(to: request.mac, broadcast: request.destination, port: request.port, repeats: request.repeats)
            } catch {
                self?.state = .failed
                return
            }
            guard let address = request.waitsFor else {
                self?.state = .sent
                return
            }
            self?.state = .waiting
            let clock = ContinuousClock()
            let began = clock.now
            for await event in Pinger().ping(address, options: PingOptions()) {
                guard let self, !Task.isCancelled else { return }
                switch event {
                case let .reply(sequence, roundTripTime, ttl, bytes):
                    self.add(PingSample(sequence: sequence, milliseconds: Format.milliseconds(roundTripTime), ttl: ttl, bytes: bytes))
                    self.state = .awake(after: clock.now - began, at: .now)
                    awake(roundTripTime)
                    return
                case let .timeout(sequence):
                    self.add(PingSample(sequence: sequence))
                    if clock.now - began >= Self.patience {
                        self.state = .timedOut
                        return
                    }
                case .finished:
                    break
                case .failed:
                    self.state = .failed
                    return
                }
            }
        }
    }

    private func add(_ sample: PingSample) {
        samples.append(sample)
        if samples.count > PingSession.window { samples.removeFirst(samples.count - PingSession.window) }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}
