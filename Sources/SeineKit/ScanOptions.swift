/// How a scan behaves. The defaults suit a home or office network.
public struct ScanOptions: Hashable, Sendable {
    /// The most hosts the scan covers. A larger subnet makes the scan fail before it starts.
    public var maximumHosts = Subnet.defaultHostLimit

    /// Whether hosts are pinged. Off, no echo request is sent and `ScanSummary.usedPing` is
    /// false: devices are then found through the other methods alone.
    public var usesPing = true
    /// Whether the ARP table is used: read, and filled by making the kernel ask for every
    /// address. Off, `ScanSummary.usedARP` is false and devices have no MAC address or vendor.
    public var usesARP = true

    /// How long to wait for an echo reply before the host is retried or given up on.
    public var pingTimeout: Duration = .seconds(1)
    /// Extra echo requests for a host that stays silent. Wi-Fi drops packets, and a sleeping
    /// phone often answers only the second one.
    public var pingRetries = 1
    /// The most echo requests sent per second.
    public var pingsPerSecond = 500
    /// The most echo requests that wait for their answer at the same time. With the default
    /// send rate and timeout never more than about 500 are under way, so the default of 512
    /// holds nothing back. A smaller number is gentler on a weak network and slower: every
    /// silent host keeps its place until its timeout has passed.
    public var concurrentPings = 512

    /// How often the ARP table is read while the hosts are being pinged. Entries appear over
    /// time. The table is read once more when all pings are done.
    public var arpPolls = 3
    public var arpPollInterval: Duration = .milliseconds(500)

    public var resolvesHostnames = true
    public var hostnameTimeout: Duration = .seconds(2)
    /// The most name lookups (reverse DNS and NetBIOS) under way at the same time.
    public var concurrentHostnameLookups = 16

    /// Whether a device that is still without a name is asked for its NetBIOS name: one small
    /// UDP question to port 137, which Windows computers and many NAS boxes and printers
    /// answer. Off by default, because it sends a packet to every device found.
    public var resolvesNetBIOS = false
    public var netBIOSTimeout: Duration = .seconds(1)

    public var browsesBonjour = true
    /// How long a scan listens when Bonjour is all it has, because ping and ARP are both off.
    /// Such a scan finds only devices that announce a service, and only in this time.
    public var bonjourListenTime: Duration = .seconds(5)

    /// Whether every device found is asked over multicast DNS for its name and its services:
    /// two small UDP questions to its port 5353. Phones and tablets, which announce little by
    /// themselves, usually answer.
    public var asksDevices = true
    public var deviceAnswerTimeout: Duration = .seconds(1)
    /// The most devices that are being asked at the same time.
    public var concurrentDeviceQuestions = 64

    /// Whether devices that speak UPnP are searched for: one multicast question, and one small
    /// download from every device that answers. Televisions, speakers, routers and consoles
    /// then give their name, maker and model.
    public var searchesUPnP = true
    /// How long answers to the UPnP search are waited for. A scan lasts at least this long.
    public var upnpListenTime: Duration = .seconds(2.5)

    /// The TCP ports tried on every device. Empty means no port scan.
    public var ports: [PortService] = PortService.common
    public var portTimeout: Duration = .seconds(1)
    /// The most devices whose ports are scanned at the same time.
    public var concurrentPortScans = 8
    /// The most connections tried at the same time on one device. Small, because cheap devices
    /// stall or reset when many connections arrive at once. Together with
    /// `concurrentPortScans` this bounds the open connections of the whole scan.
    public var concurrentPortsPerDevice = 8

    /// The least time between two updates of the same device.
    public var updateInterval: Duration = .milliseconds(300)

    public init() {}
}

/// What a scan reports while it runs.
public enum ScanEvent: Sendable {
    /// The scan has begun and will try this many addresses.
    case started(totalHosts: Int)
    /// This many addresses have answered ping or were given up on.
    case progress(done: Int, total: Int)
    /// A device was seen for the first time.
    case deviceFound(Device)
    /// More became known about a device that was reported before. The value is the whole
    /// device, not the difference.
    case deviceUpdated(Device)
    /// The scan ran to its end. The last event.
    case finished(ScanSummary)
    /// The scan could not run. The last event.
    case failed(ScanError)
}

/// How a scan went.
public struct ScanSummary: Hashable, Sendable {
    public var subnet: Subnet
    public var hostsScanned: Int
    public var devicesFound: Int
    public var duration: Duration
    /// False when the environment did not allow the ping socket. Devices were then found
    /// through the ARP table alone.
    public var usedPing: Bool
    /// False when the ARP table could not be read. No MAC addresses and vendors then.
    public var usedARP: Bool

    public init(subnet: Subnet, hostsScanned: Int, devicesFound: Int, duration: Duration, usedPing: Bool, usedARP: Bool) {
        self.subnet = subnet
        self.hostsScanned = hostsScanned
        self.devicesFound = devicesFound
        self.duration = duration
        self.usedPing = usedPing
        self.usedARP = usedARP
    }
}

/// Why a scan could not run.
public enum ScanError: Error, Hashable, Sendable {
    /// The subnet holds more hosts than `ScanOptions.maximumHosts`.
    case tooManyHosts(count: Int, limit: Int)
    /// There is no way to find devices: neither the ping socket nor the ARP table is available
    /// (typical for a sandbox without network access), or every method is switched off.
    case discoveryUnavailable
}
