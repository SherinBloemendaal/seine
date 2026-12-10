import Foundation

/// The mutable state of one scan: the devices found so far and what was reported about them.
///
/// Ping, ARP, Bonjour and every enrichment task run concurrently and all report here. The
/// actor puts their findings in order one at a time, and is the only place events are emitted
/// from, so the stream sees them in a consistent order.
actor ScanSession {
    private var ledger: DeviceLedger
    private let total: Int
    private let events: AsyncStream<ScanEvent>.Continuation
    /// Where newly found devices are queued for a host name and for a port scan. Nil when
    /// that kind of enrichment is off.
    private let hostnameQueue: AsyncStream<IPv4Address>.Continuation?
    private let portQueue: AsyncStream<IPv4Address>.Continuation?
    private let identityQueue: AsyncStream<IPv4Address>.Continuation?

    private var done = 0
    private var reportedDone = 0

    init(
        ledger: DeviceLedger,
        total: Int,
        events: AsyncStream<ScanEvent>.Continuation,
        hostnameQueue: AsyncStream<IPv4Address>.Continuation?,
        portQueue: AsyncStream<IPv4Address>.Continuation?,
        identityQueue: AsyncStream<IPv4Address>.Continuation? = nil
    ) {
        self.ledger = ledger
        self.total = total
        self.events = events
        self.hostnameQueue = hostnameQueue
        self.portQueue = portQueue
        self.identityQueue = identityQueue
    }

    var deviceCount: Int {
        ledger.devices.count
    }

    /// Whether the device has a name by now, from whatever source.
    func hasHostname(_ address: IPv4Address) -> Bool {
        ledger.devices[address]?.hostname != nil
    }

    /// Takes one finding. A device seen for the first time is reported at once and queued for
    /// enrichment; anything else waits for the next `flush`.
    func observe(_ observation: Observation, for address: IPv4Address) {
        guard let found = ledger.record(observation, for: address, at: .now, date: Date()) else { return }
        events.yield(.deviceFound(found))
        hostnameQueue?.yield(address)
        portQueue?.yield(address)
        identityQueue?.yield(address)
    }

    /// Takes the outcome of the ping to one host.
    func record(_ outcome: PingOutcome) {
        done += 1
        if case let .reply(address, roundTrip) = outcome {
            observe(.pingReply(roundTrip: roundTrip), for: address)
        }
    }

    /// Takes one reading of the ARP table. Only complete entries for a real device inside the
    /// scanned subnet count.
    func observe(neighbours: [ARPEntry], in subnet: Subnet) {
        let hosts = subnet.hostRange
        for entry in neighbours {
            guard let mac = entry.mac, mac.isUnicast, hosts.contains(entry.address) else { continue }
            observe(.neighbour(mac), for: entry.address)
        }
    }

    /// Without ping there is no per-host outcome; the hosts are all done when discovery is.
    func markAllHostsDone() {
        done = total
    }

    /// No more devices will be found: lets the enrichment queues run empty and end.
    func discoveryEnded() {
        hostnameQueue?.finish()
        portQueue?.finish()
        identityQueue?.finish()
    }

    /// Reports progress when it moved, and the device updates that are due. Called at a steady
    /// beat, which is what keeps the number of events per second bounded.
    func flush(force: Bool = false) {
        if done != reportedDone {
            reportedDone = done
            events.yield(.progress(done: done, total: total))
        }
        for device in ledger.dueUpdates(at: .now, force: force) {
            events.yield(.deviceUpdated(device))
        }
    }
}
