/// The running numbers of a series of pings: how many went out, how many came back, and how
/// long the answers took.
///
/// A plain value that adds up what it is told. Feed it every event of a ping as it arrives and
/// read the numbers at any moment; nothing in it waits or touches the network.
///
///     var statistics = PingStatistics()
///     for await event in pinger.ping(address) {
///         statistics.record(event)
///     }
public struct PingStatistics: Hashable, Sendable {
    /// The requests whose fate is known: answered or given up on. A request that still waits
    /// for its answer is not counted yet.
    public private(set) var sent = 0
    /// The requests that were answered in time.
    public private(set) var received = 0
    /// The shortest round trip. Nil until the first answer.
    public private(set) var minimum: Duration?
    /// The longest round trip. Nil until the first answer.
    public private(set) var maximum: Duration?

    /// The mean of the round trips in seconds, and the sum of the squared distances to it.
    /// Kept up per answer, so no list of all answers is needed however long the ping runs.
    private var mean = 0.0
    private var spread = 0.0

    public init() {}

    /// The requests that were given up on.
    public var lost: Int {
        sent - received
    }

    /// The share of the requests that got no answer, from 0 to 1. Zero before the first one.
    public var lossFraction: Double {
        sent == 0 ? 0 : Double(lost) / Double(sent)
    }

    /// The mean round trip. Nil until the first answer.
    public var average: Duration? {
        received == 0 ? nil : .seconds(mean)
    }

    /// How far the round trips lie from their mean (the standard deviation over all answers,
    /// as `ping` prints it). Nil until the first answer, zero after one.
    public var standardDeviation: Duration? {
        received == 0 ? nil : .seconds((spread / Double(received)).squareRoot())
    }

    /// Counts one answer.
    public mutating func recordReply(roundTripTime: Duration) {
        sent += 1
        received += 1
        minimum = min(minimum ?? roundTripTime, roundTripTime)
        maximum = max(maximum ?? roundTripTime, roundTripTime)
        let parts = roundTripTime.components
        let seconds = Double(parts.seconds) + Double(parts.attoseconds) / 1e18
        let distance = seconds - mean
        mean += distance / Double(received)
        spread += distance * (seconds - mean)
    }

    /// Counts one request that got no answer.
    public mutating func recordTimeout() {
        sent += 1
    }

    /// Counts what a ping event tells. Events that are not about one request change nothing.
    public mutating func record(_ event: PingEvent) {
        switch event {
        case let .reply(_, roundTripTime, _, _): recordReply(roundTripTime: roundTripTime)
        case .timeout: recordTimeout()
        case .finished, .failed: break
        }
    }
}
