import AppKit
import SeineKit
import SwiftUI

/// The panel beside the list: everything about one device, in three views.
struct DeviceInspector: View {
    @Bindable var app: AppModel
    let device: DeviceRecord
    @State private var isRenaming = false
    @State private var newName = ""

    /// The Wake-on-LAN packet that was sent for this device, while its result is shown.
    private var wake: WakeSession? {
        app.wake?.request.deviceID == device.id ? app.wake : nil
    }

    private var isWaking: Bool {
        wake?.state == .waiting || wake?.state == .sending
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                // Never wider than the panel: what does not fit shrinks or is cut short.
                VStack(alignment: .leading, spacing: 0) {
                    identity
                    switch app.inspectorTab {
                    case .overview: overview
                    case .ping: pingTab
                    case .ports: PortPanel(app: app, device: device).padding(.horizontal, 20).padding(.vertical, 16)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .tint(Theme.accent)
        .onChange(of: device.id, initial: true) {
            app.devicePing.retarget(device.address.description)
            app.portScan.retarget(device.address)
        }
        .alert(L("Rename device"), isPresented: $isRenaming) {
            TextField(L("Name"), text: $newName, prompt: Text(device.foundName ?? L("Name")))
            Button(L("Save")) {
                let name = newName.trimmingCharacters(in: .whitespaces)
                app.update(device.id) { $0.customName = name.isEmpty ? nil : name }
            }
            Button(L("Cancel"), role: .cancel) {}
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            Picker(L("View"), selection: $app.inspectorTab) {
                Text(L("Overview")).tag(InspectorTab.overview)
                Text(L("Ping")).tag(InspectorTab.ping)
                Text(L("Ports")).tag(InspectorTab.ports)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Spacer(minLength: 0)
            Menu {
                Button(L("Rename…"), systemImage: "pencil", action: rename)
                Picker(L("Kind"), selection: Binding(
                    get: { device.chosenKind },
                    set: { kind in app.update(device.id) { $0.chosenKind = kind } }
                )) {
                    Text(String(format: L("Automatic (%@)"), device.guessedKind.title)).tag(DeviceKind?.none)
                    Divider()
                    ForEach(DeviceKind.allCases, id: \.self) { kind in
                        Label(kind.title, systemImage: kind.symbol).tag(Optional(kind))
                    }
                }
                Divider()
                DeviceMenu(app: app, device: device, isInInspector: true)
            } label: {
                Label(L("More actions"), systemImage: "ellipsis")
            }
            .labelStyle(.iconOnly)
            .menuIndicator(.hidden)
            .buttonStyle(.borderless)
            .fixedSize()
            Button(L("Close Details"), systemImage: "xmark") { app.closeInspector() }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help(L("Close Details"))
        }
        .padding(.leading, 20)
        .padding(.trailing, 12)
        .frame(height: 52)
    }

    private func rename() {
        newName = device.customName ?? ""
        isRenaming = true
    }

    // MARK: Identity

    private var identity: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                IconTile(symbol: device.kind.symbol, tone: device.tone, size: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text(device.displayName)
                        .font(.system(size: 17, weight: .semibold))
                        .lineLimit(1)
                    statusLine
                }
            }
            if app.inspectorTab != .ping, !badges.isEmpty {
                HStack(spacing: 6) {
                    ForEach(badges, id: \.text) { Badge(text: $0.text, tone: $0.tone) }
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
    }

    private var statusLine: some View {
        HStack(spacing: 6) {
            if isWaking {
                ProgressView().controlSize(.mini)
                Text(L("Waking up…")).fontWeight(.medium)
            } else if device.isOnline {
                StatusDot(isOnline: true)
                Text(L("Online")).fontWeight(.medium).foregroundStyle(Theme.positive)
                if device.responseMilliseconds != nil { Text(verbatim: "· \(device.responseTime)") }
            } else {
                StatusDot(isOnline: false)
                Text(L("Offline")).fontWeight(.medium)
                Text(verbatim: "· " + String(format: L("last seen %@"), Format.day(device.lastSeen)))
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .monospacedDigit()
        .lineLimit(1)
    }

    private var badges: [(text: String, tone: Tone)] {
        var list: [(String, Tone)] = []
        if device.isNew { list.append((L("New"), .attention)) }
        if device.isFavorite { list.append((L("Favourite"), .neutral)) }
        if device.isGateway { list.append((L("Gateway"), .neutral)) }
        if device.isThisMac { list.append((L("This Mac"), .neutral)) }
        if device.hasPrivateAddress { list.append((L("Private MAC"), .neutral)) }
        if device.kind.category != .unknown { list.append((device.kind.category.title, .neutral)) }
        return list.map { (text: $0.0, tone: $0.1) }
    }

    // MARK: Overview

    @ViewBuilder private var overview: some View {
        if let wake {
            WakeProgress(app: app, device: device, session: wake)
        } else if !device.isOnline {
            NoticeBlock(
                kind: .warning,
                symbol: "exclamationmark.triangle",
                title: String(format: L("%@ does not answer"), device.displayName),
                message: device.mac == nil
                    ? L("The device is probably switched off or asleep.")
                    : L("The device is probably switched off or asleep. Wake-on-LAN can switch it on from a distance.")
            ) {
                if device.mac != nil {
                    Button(L("Send Wake-on-LAN"), systemImage: "power") { app.wakeTargetID = device.id }
                        .buttonStyle(.glassProminent)
                        .tint(Theme.accent)
                }
                Button(L("Ping Again"), systemImage: "waveform.path.ecg") { app.ping(device) }
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
        }
        if device.isOnline {
            actions
        }
        section(L("Details"), accessory: {
            Button(L("Rename"), systemImage: "pencil", action: rename)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
        }) {
            ForEach(facts) { FactRow(row: $0) }
        }
        if wake == nil {
            section(L("Notifications")) {
                if !device.isOnline {
                    toggle(L("Notify when this device comes online"), \.notifiesOnline)
                }
                toggle(L("Notify when this device goes offline"), \.notifiesOffline)
                if device.isOnline {
                    toggle(L("Notify when the IP address changes"), \.notifiesAddressChange)
                }
            }
        }
    }

    private func toggle(_ title: String, _ keyPath: WritableKeyPath<DeviceRecord, Bool>) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Toggle(title, isOn: Binding(
                get: { device[keyPath: keyPath] },
                set: { isOn in app.update(device.id) { $0[keyPath: keyPath] = isOn } }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
        }
        .frame(minHeight: 32)
    }

    private func section(_ title: String, @ViewBuilder accessory: () -> some View = { EmptyView() }, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            HStack {
                Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                accessory()
            }
            .frame(minHeight: 28)
            .padding(.top, 12)
            .padding(.bottom, 4)
            .padding(.horizontal, 20)
            VStack(alignment: .leading, spacing: 0) { content() }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.bottom, 14)
        }
        .padding(.top, 16)
    }

    private var facts: [InfoRow] {
        var rows = [InfoRow(L("IP address"), device.address.description, copies: true)]
        if let mac = device.mac {
            rows.append(InfoRow(L("MAC address"), mac.description, isMonospaced: true, copies: true))
        }
        rows.append(InfoRow(L("Manufacturer"), device.vendorTitle))
        if let model = device.modelName { rows.append(InfoRow(L("Model"), model)) }
        if let hostname = device.hostname { rows.append(InfoRow(L("Hostname"), hostname)) }
        if !device.services.isEmpty {
            let types = Set(device.services.map(\.type)).sorted().joined(separator: ", ")
            rows.append(InfoRow(L("Services"), types))
        }
        if device.chosenKind == nil, let evidence = device.guessedBy {
            rows.append(InfoRow(L("Recognised by"), evidence.title))
        }
        rows.append(InfoRow(L("Known since"), device.firstSeen.formatted(.dateTime.day().month(.abbreviated).year())))
        if !device.openPorts.isEmpty {
            rows.append(InfoRow(L("Open ports"), device.openPorts.map(String.init).joined(separator: ", ")))
        }
        if let lastWake = device.lastWake {
            rows.append(InfoRow(L("Wake-on-LAN"), String(format: L("Last worked %@"), lastWake.formatted(.dateTime.day().month(.abbreviated)))))
        }
        return rows
    }

    // MARK: Actions

    private var actions: some View {
        let web = PortHint.webURL(device.address, ports: device.openPorts)
        return Grid(horizontalSpacing: 8, verticalSpacing: 8) {
            GridRow {
                ActionTile(title: L("Ping"), symbol: "waveform.path.ecg") { app.ping(device) }
                ActionTile(title: L("Port Scan"), symbol: "cable.connector") { app.scanPorts(device) }
                ActionTile(title: L("Traceroute"), symbol: "point.bottomleft.forward.to.point.topright.scurvepath") { app.trace(device) }
            }
            GridRow {
                ActionTile(title: L("Open Web"), symbol: "arrow.up.forward.square") {
                    if let web { NSWorkspace.shared.open(web) }
                }
                .disabled(web == nil)
                ActionTile(title: L("SSH"), symbol: "terminal") {
                    if let url = URL(string: "ssh://\(device.address)") { NSWorkspace.shared.open(url) }
                }
                .disabled(!device.openPorts.contains(22))
                // An online device is awake already; the offline notice offers this instead.
                ActionTile(title: L("Wake-on-LAN"), symbol: "power") { app.wakeTargetID = device.id }
                    .disabled(device.isOnline || device.mac == nil)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
    }

    // MARK: Ping

    private var pingTab: some View {
        PingPanel(session: app.devicePing, device: device) { app.wakeTargetID = $0.id }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .task(id: device.id) {
                app.devicePing.retarget(device.address.description)
                if !app.devicePing.isRunning, app.devicePing.statistics.sent == 0 { app.devicePing.start() }
            }
    }
}

/// One of the six actions of a device: an icon above a word.
private struct ActionTile: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 16, weight: .medium)).foregroundStyle(Theme.accent)
                Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 60)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // A plain fill: the pane itself is the glass, and glass does not go on glass.
        .background(isHovered ? Theme.skeleton : Theme.badge, in: .rect(cornerRadius: 10, style: .continuous))
        .onHover { isHovered = $0 }
        .opacity(isEnabled ? 1 : 0.45)
    }
}

/// A label, a value and sometimes a copy button, in the details list.
private struct FactRow: View {
    let row: InfoRow

    var body: some View {
        HStack(spacing: 10) {
            Text(row.label)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(width: 96, alignment: .leading)
            Text(row.value ?? "-")
                .font(row.isMonospaced ? .system(size: 12, design: .monospaced) : .system(size: 13))
                .lineLimit(row.isMonospaced ? 1 : 2)
                .minimumScaleFactor(row.isMonospaced ? 0.8 : 1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if row.copies, let value = row.value {
                Button(String(format: L("Copy %@"), row.label), systemImage: "doc.on.doc") { Pasteboard.copy(value) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(minHeight: 28)
    }
}

/// What happened to the Wake-on-LAN packet: sent, waiting with a ping, awake, or no answer.
private struct WakeProgress: View {
    @Bindable var app: AppModel
    let device: DeviceRecord
    let session: WakeSession

    private var request: WakeRequest { session.request }

    private var route: String {
        String(format: L("To %@ via %@, port %@."), request.mac.description, request.destination.description, String(request.port))
    }

    private var sentTitle: String {
        String(format: L("Magic packet sent %@×"), Format.count(request.repeats))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            block
            if session.state == .waiting || session.state == .timedOut, !session.samples.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L("Pinging while waiting")).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    PingChart(samples: session.samples)
                    LogBox(samples: session.samples, address: device.address.description, lines: 3)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .animation(.snappy(duration: 0.3), value: session.state)
    }

    @ViewBuilder private var block: some View {
        switch session.state {
        case .sending:
            NoticeBlock(kind: .info, symbol: nil, title: L("Sending the magic packet…"), message: route) {}
        case .sent:
            NoticeBlock(kind: .info, symbol: "paperplane", title: sentTitle, message: route) {
                Button(L("Close")) { app.dismissWake() }
            }
        case .waiting:
            TimelineView(.periodic(from: session.startedAt, by: 1)) { timeline in
                NoticeBlock(
                    kind: .info,
                    symbol: nil,
                    title: sentTitle,
                    message: route + " " + String(format: L("Waiting for an answer… %@"), timer(timeline.date))
                ) {
                    Button(L("Cancel")) { app.dismissWake() }
                    Button(L("Send Again"), systemImage: "arrow.clockwise") { app.sendWake(request) }
                }
            }
        case let .awake(after, at):
            NoticeBlock(
                kind: .success,
                symbol: "checkmark.circle",
                title: String(format: L("%@ is awake"), device.displayName),
                message: String(
                    format: L("Online after %@ seconds. First answer to a ping at %@."),
                    Format.count(max(1, Int((Format.milliseconds(after) / 1000).rounded()))),
                    at.formatted(date: .omitted, time: .standard)
                )
            ) {
                if device.openPorts.contains(22) {
                    Button(L("Open SSH"), systemImage: "terminal") {
                        if let url = URL(string: "ssh://\(device.address)") { NSWorkspace.shared.open(url) }
                    }
                }
                Button(L("Close")) { app.dismissWake() }
            }
        case .timedOut:
            NoticeBlock(
                kind: .warning,
                symbol: "exclamationmark.triangle",
                title: String(format: L("%@ did not wake up"), device.displayName),
                message: L("No answer within 2 minutes. Check that Wake-on-LAN is switched on in the device, and that it is connected by cable or supports waking over Wi-Fi.")
            ) {
                Button(L("Send Again"), systemImage: "arrow.clockwise") { app.sendWake(request) }
                Button(L("Close")) { app.dismissWake() }
            }
        case .failed:
            NoticeBlock(
                kind: .warning,
                symbol: "exclamationmark.triangle",
                title: L("The packet could not be sent"),
                message: L("Check the connection and try again.")
            ) {
                Button(L("Send Again"), systemImage: "arrow.clockwise") { app.sendWake(request) }
                Button(L("Close")) { app.dismissWake() }
            }
        }
    }

    private func timer(_ now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(session.startedAt)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

/// The port scan of the device in the panel.
private struct PortPanel: View {
    @Bindable var app: AppModel
    let device: DeviceRecord

    private var session: PortScanSession { app.portScan }

    /// Ports worth naming when they turn out closed.
    private static let notable: [UInt16] = [22, 80, 443]

    private var closed: [PortService] {
        guard session.duration != nil else { return [] }
        let open = Set(session.open.map(\.port))
        return Self.notable.filter { session.scanned.contains($0) && !open.contains($0) }.map { PortService(port: $0) }
    }

    var body: some View {
        @Bindable var session = app.portScan
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Picker(L("Ports"), selection: $session.choice) {
                    ForEach(PortChoice.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .frame(maxWidth: .infinity, alignment: .leading)
                .disabled(session.isRunning)
                if session.isRunning {
                    Button(L("Stop"), systemImage: "stop.fill") { session.stop() }
                } else {
                    Button(session.duration == nil ? L("Scan") : L("Again"), systemImage: session.duration == nil ? "play.fill" : "arrow.clockwise") {
                        app.scanPorts(device)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(Theme.accent)
                }
            }
            if session.choice == .custom {
                TextField(L("Ports"), text: $session.customText, prompt: Text(verbatim: "22, 80, 8000-8100"))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .disabled(session.isRunning)
                    .onSubmit { app.scanPorts(device) }
            }
            if let problem = session.problem {
                Text(problem).font(.callout).foregroundStyle(Theme.failure)
            }
            if session.isRunning {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    ProgressView(value: Double(session.done), total: Double(max(session.total, 1)))
                        .accessibilityLabel(L("Port scan"))
                    Text(String(format: L("%@ / %@"), Format.count(session.done), Format.count(session.total)))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            if !session.open.isEmpty || !closed.isEmpty {
                table
            }
            footer
            if session.duration != nil {
                result
            }
        }
        .animation(.snappy(duration: 0.25), value: session.open.count)
        .animation(.snappy(duration: 0.25), value: session.isRunning)
    }

    private var table: some View {
        VStack(spacing: 0) {
            ResultRow(isHeader: true) {
                Text(L("Port")).cell(0.20)
                Text(L("Service")).cell(0.46)
                Text(L("Status")).cell(0.34)
            }
            ForEach(session.open, id: \.port) { service in
                row(service, isOpen: true).transition(.opacity.combined(with: .move(edge: .top)))
            }
            ForEach(closed, id: \.port) { row($0, isOpen: false) }
        }
        .clipShape(.rect(cornerRadius: 8, style: .continuous))
    }

    private func row(_ service: PortService, isOpen: Bool) -> some View {
        ResultRow {
            Text(String(service.port)).font(.system(size: 12, design: .monospaced)).cell(0.20)
            Text(service.name).cell(0.46)
            HStack(spacing: 6) {
                StatusDot(isOnline: isOpen)
                Text(isOpen ? L("Open") : L("Closed"))
                    .fontWeight(isOpen ? .medium : .regular)
                    .foregroundStyle(isOpen ? AnyShapeStyle(Theme.positive) : AnyShapeStyle(.secondary))
            }
            .cell(0.34)
        }
        .frame(height: 34)
    }

    @ViewBuilder private var footer: some View {
        if session.isRunning {
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                Text(session.secondsLeft(now: timeline.date).map { String(format: L("About %@ s left"), Format.count($0)) } ?? L("Scanning…"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        } else if let duration = session.duration {
            Text(String(format: L("%@ ports scanned in %@ · %@ open"), Format.count(session.done), Format.seconds(duration), Format.count(session.open.count)))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }

    @ViewBuilder private var result: some View {
        let ports = session.open.map(\.port)
        let web = PortHint.webURL(device.address, ports: ports)
        if let hint = PortHint.guess(ports), device.kind == .unknown || device.isNew {
            NoticeBlock(kind: .info, symbol: "info.circle", title: hint.title, message: hint.reason) {
                if let web {
                    Button(String(format: L("Open %@"), web.absoluteString), systemImage: "arrow.up.forward.square") { NSWorkspace.shared.open(web) }
                }
                if device.isNew {
                    Button(L("Mark as Known"), systemImage: "checkmark") { app.markKnown(device.id) }
                }
            }
        } else if session.open.isEmpty {
            NoticeBlock(kind: .info, symbol: "info.circle", title: L("No open ports found"), message: L("The device answers on none of the scanned ports. A firewall can hide them.")) {}
        } else if let web {
            Button(String(format: L("Open %@"), web.absoluteString), systemImage: "arrow.up.forward.square") { NSWorkspace.shared.open(web) }
                .controlSize(.small)
        }
    }
}
