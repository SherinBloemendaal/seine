import Foundation
import Network
import Observation
import SeineKit

/// Which devices the list shows.
enum DeviceFilter: Hashable {
    case all
    case online
    case offline
    case new
    case category(DeviceCategory)

    func includes(_ device: DeviceRecord) -> Bool {
        switch self {
        case .all: true
        case .online: device.isOnline
        case .offline: !device.isOnline
        case .new: device.isNew
        case let .category(category): device.kind.category == category
        }
    }

    var title: String {
        switch self {
        case .all: L("All devices")
        case .online: L("Online")
        case .offline: L("Offline")
        case .new: L("New")
        case let .category(category): category.title
        }
    }
}

/// What the main area of the window shows.
enum Screen: Hashable {
    case devices(DeviceFilter)
    case networkInfo
    case ping
    case traceroute
    case dns
    case wake
}

/// Whether a scan can run at all right now.
enum NetworkAvailability: Equatable {
    /// The interfaces have not been read yet.
    case checking
    case connected
    /// No Wi-Fi and no Ethernet.
    case disconnected
    /// macOS keeps the app off the local network (Privacy & Security, Local Network).
    case denied
}

/// The scan that is running.
struct ScanProgress: Equatable {
    var done = 0
    var total = 0
    var startedAt: Date
    var isBackground: Bool

    var fraction: Double {
        total > 0 ? min(1, Double(done) / Double(total)) : 0
    }

    /// How long the rest will take at the pace so far. Nil until there is a pace to go by.
    func remaining(now: Date) -> Duration? {
        let elapsed = now.timeIntervalSince(startedAt)
        guard done > 0, total > done, elapsed > 0.5 else { return nil }
        return .seconds(elapsed / Double(done) * Double(total - done))
    }
}

/// What a finished scan changed, for the notifications.
struct ScanOutcome {
    var networkName: String
    var newDevices: [DeviceRecord]
    var wentOffline: [DeviceRecord]
    var cameOnline: [DeviceRecord]
    var addressChanged: [AddressChange]
    var wasBackground: Bool
}

/// A device that answers at another address than before.
struct AddressChange {
    var device: DeviceRecord
    var previous: SeineKit.IPv4Address
}

/// The views of the panel beside the list.
enum InspectorTab: Hashable {
    case overview
    case ping
    case ports
}

/// The state of the app: the networks of this Mac, the devices found on the chosen one, and
/// the scan that is running. Everything the windows show comes from here.
@Observable
final class AppModel {
    let settings: AppSettings
    @ObservationIgnored private let storage: any NetworkStorage
    @ObservationIgnored private let scanner: SeineKit.Scanner
    @ObservationIgnored private let now: @Sendable () -> Date

    private(set) var availability: NetworkAvailability = .checking
    private(set) var interfaces: [NetworkInterface] = []
    /// What each interface is called: the Wi-Fi name, or else the name of its port.
    private(set) var networkNames: [String: String] = [:]
    private(set) var interfaceKinds: [String: InterfaceKind] = [:]
    var selectedInterfaceID: String? {
        didSet {
            guard oldValue != selectedInterfaceID else { return }
            Task { await loadNetwork() }
        }
    }

    /// The network on screen: its devices and when it was last scanned.
    private(set) var network: NetworkRecord?
    private(set) var progress: ScanProgress?
    private(set) var scanFailure: String?
    /// The devices that showed up in the scan that is running. While it runs the list shows
    /// only these, as they come in.
    private var seenThisScan: Set<String> = []
    /// The networks scanned before, for the last results when the Mac is offline.
    private(set) var knownNetworks: [NetworkRecord] = []

    var screen: Screen = .devices(.all)
    var search = ""
    var sortOrder = [KeyPathComparator(\DeviceRecord.address)]
    /// The device whose details are open.
    var openedDeviceID: String?
    /// The device a Wake-on-LAN sheet is open for.
    var wakeTargetID: String?
    var isAskingForRange = false
    /// What the tool screens start with when they are opened from a device.
    var inspectorTab = InspectorTab.overview
    /// The host the Traceroute screen starts with when it opens.
    var traceTarget = ""
    /// The ping and the port scan of the panel beside the list, and the ping of the tool.
    let devicePing = PingSession()
    let portScan = PortScanSession()
    let toolPing = PingSession()
    /// The Wake-on-LAN packet that was sent last, while its result is on screen.
    private(set) var wake: WakeSession?
    @ObservationIgnored private var stateAtScanStart: [String: (address: SeineKit.IPv4Address, isOnline: Bool)] = [:]

    /// Called on the main actor when a scan has finished.
    @ObservationIgnored var scanFinished: ((ScanOutcome) -> Void)?

    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var backgroundTask: Task<Void, Never>?
    @ObservationIgnored private var pathMonitor: NWPathMonitor?

    init(
        settings: AppSettings = AppSettings(),
        storage: any NetworkStorage = NetworkFiles(),
        scanner: SeineKit.Scanner = SeineKit.Scanner(),
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.settings = settings
        self.storage = storage
        self.scanner = scanner
        self.now = now
    }

    // MARK: Networks

    var interface: NetworkInterface? {
        interfaces.first { $0.id == selectedInterfaceID } ?? interfaces.first
    }

    var isScanning: Bool { progress != nil }

    /// The addresses a scan covers: the typed range, or else the network of the interface.
    var scanSubnet: Subnet? {
        settings.customRange ?? interface?.subnet
    }

    func networkName(_ interface: NetworkInterface) -> String {
        networkNames[interface.id] ?? interface.name
    }

    var networkTitle: String {
        if let interface { return networkName(interface) }
        return network?.name ?? L("No network")
    }

    static func key(for interface: NetworkInterface, gatewayMAC: MACAddress?) -> String {
        gatewayMAC?.description ?? interface.subnet.description
    }

    /// Starts watching the Mac's connections and loads what is known about the current one.
    func start() {
        if Demo.isOn {
            showDemo()
            return
        }
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor in await self?.refreshInterfaces() }
        }
        monitor.start(queue: .global(qos: .utility))
        pathMonitor = monitor
        Task {
            knownNetworks = await storage.all()
            await refreshInterfaces()
            runBackgroundScans()
        }
    }

    /// Puts the made-up network of the demo on screen. Nothing is scanned or watched.
    private func showDemo() {
        guard let interface = Demo.interface else { return }
        knownNetworks = [Demo.network(now: now())]
        interfaces = [interface]
        networkNames = [interface.id: Demo.networkName]
        interfaceKinds = [interface.id: .wifi]
        availability = .connected
        network = knownNetworks.first
        if Demo.opensDetails { openedDeviceID = Demo.openedID }
    }

    func refreshInterfaces() async {
        guard !Demo.isOn else { return }
        let found = (try? await LocalNetwork.interfaces()) ?? []
        var names: [String: String] = [:]
        var kinds: [String: InterfaceKind] = [:]
        for interface in found {
            let details = await LocalNetwork.details(for: interface)
            names[interface.id] = details.wifiSSID ?? details.hardwarePortName ?? interface.name
            kinds[interface.id] = details.kind ?? .other
        }
        let changed = found != interfaces
        interfaces = found
        networkNames = names
        interfaceKinds = kinds
        if found.isEmpty {
            availability = .disconnected
        } else if availability != .denied {
            availability = .connected
        }
        if selectedInterfaceID == nil || !found.contains(where: { $0.id == selectedInterfaceID }) {
            // Wi-Fi and Ethernet first: a virtual interface is rarely the one meant.
            selectedInterfaceID = found.first { kinds[$0.id] != .other }?.id ?? found.first?.id
        }
        if changed || network == nil { await loadNetwork() }
    }

    /// Checks again whether macOS lets the app onto the local network.
    func checkAccess() async {
        guard let interface else {
            availability = .disconnected
            return
        }
        switch await LocalNetwork.access(on: interface) {
        case .denied: availability = .denied
        case .allowed, .undetermined: availability = .connected
        }
    }

    private func loadNetwork() async {
        guard let interface else {
            // Offline: the last network that was scanned stays on screen.
            if network == nil { network = knownNetworks.max { ($0.lastScan ?? .distantPast) < ($1.lastScan ?? .distantPast) } }
            return
        }
        let subnetKey = interface.subnet.description
        // The record is stored under the gateway's MAC address once a scan learned it.
        let match = knownNetworks.first { $0.subnet == subnetKey && $0.devices.contains { $0.isGateway && $0.address == interface.gateway } }
            ?? knownNetworks.first { $0.key == subnetKey }
        network = match ?? NetworkRecord(key: subnetKey, name: networkName(interface), subnet: subnetKey)
        network?.name = networkName(interface)
        openedDeviceID = nil
    }

    // MARK: Devices

    /// The devices of the network on screen. While a scan runs: the ones it found so far.
    var devices: [DeviceRecord] {
        guard let network else { return [] }
        guard progress?.isBackground == false else { return network.devices }
        return network.devices.filter { seenThisScan.contains($0.id) }
    }

    var hasScanned: Bool {
        network?.lastScan != nil || isScanning
    }

    func count(_ filter: DeviceFilter) -> Int {
        devices.count { filter.includes($0) }
    }

    /// The rows of the list: filtered by the sidebar and the search field, in the chosen order.
    var visibleDevices: [DeviceRecord] {
        guard case let .devices(filter) = screen else { return [] }
        return devices.filter { filter.includes($0) && $0.matches(search) }.sorted(using: sortOrder)
    }

    func device(_ id: String?) -> DeviceRecord? {
        guard let id else { return nil }
        return network?.devices.first { $0.id == id }
    }

    var newDevices: [DeviceRecord] {
        devices.filter(\.isNew)
    }

    var favorites: [DeviceRecord] {
        (network?.devices ?? []).filter(\.isFavorite).sorted { $0.address < $1.address }
    }

    func update(_ id: String, _ change: (inout DeviceRecord) -> Void) {
        guard let index = network?.devices.firstIndex(where: { $0.id == id }) else { return }
        change(&network!.devices[index])
        save()
    }

    func markKnown(_ id: String) {
        update(id) { $0.isNew = false }
    }

    func markAllKnown() {
        guard network != nil else { return }
        for index in network!.devices.indices { network!.devices[index].isNew = false }
        save()
    }

    func forget(_ id: String) {
        network?.devices.removeAll { $0.id == id }
        if openedDeviceID == id { closeInspector() }
        save()
    }

    func clearHistory() async {
        await storage.removeAll()
        knownNetworks = []
        if let interface {
            network = NetworkRecord(key: interface.subnet.description, name: networkName(interface), subnet: interface.subnet.description)
        } else {
            network = nil
        }
    }

    private func save() {
        guard let network else { return }
        knownNetworks.removeAll { $0.key == network.key }
        knownNetworks.append(network)
        Task { await storage.save(network) }
    }

    // MARK: Scanning

    var scanOptions: ScanOptions {
        var options = ScanOptions()
        options.usesPing = settings.usesPing
        options.usesARP = settings.usesARP
        options.browsesBonjour = settings.usesBonjour
        options.resolvesNetBIOS = settings.usesNetBIOS
        // Asking a device over mDNS belongs to the same choice as listening to it.
        options.asksDevices = settings.usesBonjour
        options.searchesUPnP = settings.usesUPnP
        options.pingTimeout = settings.addressTimeout.duration
        options.concurrentPings = settings.requestLimit.rawValue
        if !settings.scansPorts { options.ports = [] }
        return options
    }

    /// Scans the network on screen. A scan that is already running goes on.
    func startScan(background: Bool = false) {
        guard !Demo.isOn, !isScanning, availability == .connected || availability == .checking, let subnet = scanSubnet, network != nil else { return }
        run(scanner.scan(subnet, options: scanOptions), background: background)
    }

    /// Takes in the events of a scan of the network on screen. Apart from `startScan`, only
    /// tests call this, with events of their own.
    @discardableResult
    func run(_ events: AsyncStream<ScanEvent>, background: Bool) -> Task<Void, Never> {
        scanFailure = nil
        seenThisScan = []
        stateAtScanStart = Dictionary(uniqueKeysWithValues: (network?.devices ?? []).map { ($0.id, ($0.address, $0.isOnline)) })
        let started = now()
        progress = ScanProgress(startedAt: started, isBackground: background)
        let task = Task { [weak self] in
            for await event in events {
                guard let self, !Task.isCancelled else { return }
                await self.handle(event, startedAt: started, background: background)
            }
        }
        scanTask = task
        return task
    }

    /// Puts a network on screen without asking the system which one the Mac is on.
    func adopt(_ record: NetworkRecord) {
        network = record
    }

    /// Stops the running scan. What it found so far stays; nothing is marked offline.
    func stopScan() {
        scanTask?.cancel()
        scanTask = nil
        guard progress != nil else { return }
        progress = nil
        finishIdentifying()
        save()
    }

    private func handle(_ event: ScanEvent, startedAt: Date, background: Bool) async {
        switch event {
        case let .started(totalHosts):
            progress?.total = totalHosts
        case let .progress(done, total):
            progress?.done = done
            progress?.total = total
        case let .deviceFound(device), let .deviceUpdated(device):
            merge(device)
        case let .finished(summary):
            await finish(summary, startedAt: startedAt, background: background)
        case let .failed(error):
            progress = nil
            scanTask = nil
            switch error {
            case let .tooManyHosts(count, limit):
                scanFailure = String(format: L("This range has %@ addresses. Seine scans at most %@ at a time."), Format.count(count), Format.count(limit))
            case .discoveryUnavailable:
                await checkAccess()
                if availability != .denied { scanFailure = L("Seine could not reach the network.") }
            }
        }
    }

    /// Puts what the scan reported about one device into the list. A device is recognised by
    /// its MAC address; until that is known, by its address.
    private func merge(_ device: Device) {
        guard network != nil else { return }
        let moment = now()
        let temporary = DeviceRecord.temporaryID(device.address)
        var devices = network!.devices

        func index(of id: String) -> Int? {
            devices.firstIndex { $0.id == id }
        }

        var target: Int?
        if let mac = device.mac {
            target = index(of: mac.description)
            if let pending = index(of: temporary) {
                if let known = target {
                    // The address answered before its MAC address was known, and that MAC
                    // belongs to a device from an earlier scan: one device, not two.
                    seenThisScan.remove(temporary)
                    devices.remove(at: pending)
                    target = pending < known ? known - 1 : known
                } else {
                    seenThisScan.remove(temporary)
                    devices[pending].id = mac.description
                    target = pending
                }
            }
        } else {
            target = index(of: temporary)
                ?? devices.firstIndex { $0.address == device.address && seenThisScan.contains($0.id) }
        }

        if let target {
            devices[target].update(from: device, at: moment)
            devices[target].isBeingIdentified = !devices[target].hasName && isScanning
            seenThisScan.insert(devices[target].id)
        } else {
            var record = DeviceRecord(device: device, at: moment)
            record.isBeingIdentified = !record.hasName
            devices.append(record)
            seenThisScan.insert(record.id)
        }
        network!.devices = devices
    }

    private func finishIdentifying() {
        guard network != nil else { return }
        for index in network!.devices.indices { network!.devices[index].isBeingIdentified = false }
    }

    private func finish(_ summary: ScanSummary, startedAt: Date, background: Bool) async {
        guard network != nil else { return }
        let isFirstScan = network!.lastScan == nil
        var wentOffline: [DeviceRecord] = []
        var appeared: [DeviceRecord] = []
        var devices = network!.devices

        // A device that answered without ever showing its MAC address, at the address of a
        // device known from before: the same device, as far as anyone can tell.
        for pending in devices.filter({ $0.id.hasPrefix("ip:") && seenThisScan.contains($0.id) }) {
            guard let known = devices.firstIndex(where: { $0.address == pending.address && !$0.id.hasPrefix("ip:") && !seenThisScan.contains($0.id) }) else { continue }
            devices[known].lastSeen = pending.lastSeen
            devices[known].responseMilliseconds = pending.responseMilliseconds
            devices[known].isOnline = true
            seenThisScan.insert(devices[known].id)
            seenThisScan.remove(pending.id)
            devices.removeAll { $0.id == pending.id }
        }

        for index in devices.indices {
            devices[index].isBeingIdentified = false
            if seenThisScan.contains(devices[index].id) {
                if devices[index].firstSeen >= startedAt {
                    devices[index].isNew = !isFirstScan
                    if !isFirstScan { appeared.append(devices[index]) }
                }
            } else if devices[index].isOnline {
                devices[index].isOnline = false
                let device = devices[index]
                if device.notifiesOffline || (device.isFavorite && settings.notifiesFavoriteOffline) { wentOffline.append(device) }
            }
        }
        var cameOnline: [DeviceRecord] = []
        var addressChanged: [AddressChange] = []
        for device in devices where seenThisScan.contains(device.id) {
            guard let before = stateAtScanStart[device.id] else { continue }
            if device.notifiesOnline, !before.isOnline { cameOnline.append(device) }
            if device.notifiesAddressChange, before.address != device.address {
                addressChanged.append(AddressChange(device: device, previous: before.address))
            }
        }

        // The gateway's MAC address names the network from now on, so another network with
        // the same addresses gets its own list.
        if summary.subnet.description == network!.subnet, let gateway = devices.first(where: \.isGateway)?.mac {
            let oldKey = network!.key
            network!.key = gateway.description
            if oldKey != network!.key { knownNetworks.removeAll { $0.key == oldKey } }
        }
        network!.devices = devices
        network!.previousScan = network!.lastScan
        network!.lastScan = now()
        network!.lastScanSeconds = Format.milliseconds(summary.duration) / 1000
        progress = nil
        scanTask = nil
        save()

        if !summary.usedPing && !summary.usedARP { await checkAccess() }
        if devices.allSatisfy(\.isThisMac), interface?.gateway != nil { await checkAccess() }

        scanFinished?(ScanOutcome(
            networkName: network!.name,
            newDevices: appeared,
            wentOffline: wentOffline,
            cameOnline: cameOnline,
            addressChanged: addressChanged,
            wasBackground: background
        ))
    }

    // MARK: Background scans

    /// Whether the background scan may run on the network on screen.
    var backgroundScanAllowedHere: Bool {
        guard let network, network.lastScan != nil else { return false }
        return settings.backgroundNetworks.isEmpty || settings.backgroundNetworks.contains(network.key)
    }

    /// Scans again every interval while the setting is on. The pause is read anew each round,
    /// so a changed interval takes effect at the next one.
    private func runBackgroundScans() {
        backgroundTask?.cancel()
        backgroundTask = Task { [weak self] in
            while !Task.isCancelled {
                let interval = self?.settings.scanInterval.duration ?? .seconds(300)
                try? await Task.sleep(for: interval)
                guard let self, !Task.isCancelled else { return }
                if self.settings.scansInBackground, self.backgroundScanAllowedHere, self.availability == .connected {
                    self.startScan(background: true)
                }
            }
        }
    }

    // MARK: Leaving the list

    /// Shows the device in the panel beside the list.
    func open(_ device: DeviceRecord, tab: InspectorTab = .overview) {
        if case .devices = screen {} else { screen = .devices(.all) }
        if !visibleDevices.contains(where: { $0.id == device.id }) {
            search = ""
            screen = .devices(.all)
        }
        openedDeviceID = device.id
        inspectorTab = tab
    }

    func closeInspector() {
        openedDeviceID = nil
        devicePing.stop()
        portScan.stop()
    }

    func ping(_ device: DeviceRecord) {
        open(device, tab: .ping)
    }

    func scanPorts(_ device: DeviceRecord) {
        open(device, tab: .ports)
        portScan.start(on: device.address) { [weak self] open in
            self?.update(device.id) { $0.openPorts = open }
        }
    }

    func trace(_ device: DeviceRecord) {
        traceTarget = device.address.description
        openedDeviceID = nil
        screen = .traceroute
    }

    // MARK: Wake-on-LAN

    /// Sends the magic packet and, when asked, pings the device until it answers.
    func sendWake(_ request: WakeRequest) {
        wake?.cancel()
        let session = WakeSession(request: request, startedAt: now())
        wake = session
        session.run { [weak self] roundTripTime in
            guard let self, let id = request.deviceID else { return }
            let moment = self.now()
            self.update(id) { device in
                device.isOnline = true
                device.lastSeen = moment
                device.lastWake = moment
                device.responseMilliseconds = Format.milliseconds(roundTripTime)
            }
        }
    }

    func dismissWake() {
        wake?.cancel()
        wake = nil
    }

    func show(_ filter: DeviceFilter) {
        openedDeviceID = nil
        screen = .devices(filter)
    }

    // MARK: Export

    /// The list on screen as comma separated text, one device per line.
    func exportCSV(_ devices: [DeviceRecord]) -> String {
        func cell(_ text: String) -> String {
            text.contains(where: { ",\"\n".contains($0) }) ? "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : text
        }
        let header = [L("Name"), L("IP address"), L("MAC address"), L("Manufacturer"), L("Kind"), L("Status"), L("Response time"), L("Last seen"), L("Open ports")]
        let formatter = ISO8601DateFormatter()
        let rows = devices.map { device in
            [
                device.displayName,
                device.address.description,
                device.mac?.description ?? "",
                device.vendorName ?? "",
                device.kind.title,
                device.isOnline ? L("Online") : L("Offline"),
                device.responseMilliseconds.map { $0.formatted(.number.precision(.fractionLength(1)).locale(Locale(identifier: "en_US_POSIX"))) } ?? "",
                formatter.string(from: device.lastSeen),
                device.openPorts.map(String.init).joined(separator: " "),
            ].map(cell).joined(separator: ",")
        }
        return ([header.map(cell).joined(separator: ",")] + rows).joined(separator: "\n") + "\n"
    }
}
