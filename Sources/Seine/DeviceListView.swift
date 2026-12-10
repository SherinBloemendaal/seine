import AppKit
import SeineKit
import SwiftUI
import UniformTypeIdentifiers

/// The list of devices with everything around it: the scan strip, the banner about new
/// devices, the empty states and the status bar.
struct DeviceListView: View {
    @Bindable var app: AppModel
    let filter: DeviceFilter
    @State private var selection: String?
    @State private var isExporting = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            content
            StatusBar(leading: statusLeading, trailing: statusTrailing)
        }
        .navigationTitle(app.progress?.isBackground == false ? L("Scanning…") : filter.title)
        .navigationSubtitle(subtitle)
        .searchable(text: $app.search, placement: .toolbar, prompt: L("Search name, IP or MAC"))
        .toolbar { toolbar }
        .fileExporter(
            isPresented: $isExporting,
            // Written only when the export panel opens, not on every redraw of the list.
            document: isExporting ? TextFile(text: app.exportCSV(app.visibleDevices)) : nil,
            contentType: .commaSeparatedText,
            defaultFilename: app.networkTitle
        ) { _ in }
        .sheet(isPresented: $app.isAskingForRange) { RangeSheet(app: app) }
        // The details float over the list as a pane of glass. The list keeps its width and
        // its columns, so nothing in it moves when the pane opens.
        .overlay(alignment: .trailing) {
            if let device = app.device(app.openedDeviceID) {
                DeviceInspector(app: app, device: device)
                    .frame(width: 360)
                    .frame(maxHeight: .infinity)
                    .glassEffect(.regular, in: .rect(cornerRadius: 22, style: .continuous))
                    .shadow(color: .black.opacity(0.18), radius: 24, y: 8)
                    .padding(10)
                    .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.28), value: app.openedDeviceID != nil)
        .onExitCommand { app.closeInspector() }
    }

    private var isForegroundScan: Bool {
        app.progress?.isBackground == false
    }

    // MARK: Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem {
            Button(L("Export"), systemImage: "square.and.arrow.up") { isExporting = true }
                .help(L("Export the list as a CSV file"))
                .disabled(app.visibleDevices.isEmpty)
        }
        ToolbarSpacer(.fixed)
        ToolbarItem {
            if isForegroundScan {
                Button(L("Stop"), systemImage: "stop.fill") { app.stopScan() }
                    .labelStyle(.titleAndIcon)
            } else {
                Button(app.network?.lastScan == nil ? L("Scan network") : L("Scan again"),
                       systemImage: app.network?.lastScan == nil ? "dot.radiowaves.left.and.right" : "arrow.clockwise") {
                    app.startScan()
                }
                .labelStyle(.titleAndIcon)
                .buttonStyle(.glassProminent)
                .tint(Theme.accent)
                .disabled(app.availability == .disconnected || app.availability == .denied)
                .keyboardShortcut("r")
            }
        }
    }

    // MARK: Texts around the list

    private var rangeText: String {
        app.scanSubnet?.description ?? ""
    }

    private var subtitle: String {
        let name = app.networkTitle
        switch app.availability {
        case .denied: return String(format: L("%@ · no access"), name)
        case .disconnected where app.network == nil: return L("No network")
        default: break
        }
        if !app.search.trimmingCharacters(in: .whitespaces).isEmpty {
            return String(format: L("%@ · %@ of %@ devices"), name, Format.count(app.visibleDevices.count), Format.count(app.devices.count))
        }
        if !app.hasScanned { return String(format: L("%@ · not scanned yet"), name) }
        return rangeText.isEmpty ? name : String(format: L("%@ · %@"), name, rangeText)
    }

    private var statusLeading: String {
        if app.availability == .denied { return L("Scan blocked by macOS") }
        if isForegroundScan {
            return String(format: L("%@ devices found"), Format.count(app.devices.count))
        }
        if !app.search.trimmingCharacters(in: .whitespaces).isEmpty {
            return String(format: L("%@ results"), Format.count(app.visibleDevices.count))
        }
        if app.availability == .disconnected { return L("Offline") }
        guard app.hasScanned else { return L("Not scanned yet") }
        return String(
            format: L("%@ devices · %@ online · %@ offline"),
            Format.count(app.count(.all)), Format.count(app.count(.online)), Format.count(app.count(.offline))
        )
    }

    private var statusTrailing: String {
        if isForegroundScan, let progress = app.progress {
            return String(format: L("%@ of %@ addresses checked"), Format.count(progress.done), Format.count(progress.total))
        }
        if let last = app.network?.lastScan {
            if app.availability == .disconnected {
                return String(format: L("Last scan %@ · %@ devices"), Format.day(last), Format.count(app.network?.devices.count ?? 0))
            }
            if let seconds = app.network?.lastScanSeconds {
                return String(format: L("Last scan %@ · took %@"), Format.day(last), Format.seconds(.seconds(seconds)))
            }
            return String(format: L("Last scan %@"), Format.day(last))
        }
        guard let interface = app.interface else { return "" }
        return String(format: L("This Mac · %@ via %@"), interface.address.description, app.interfaceKinds[interface.id]?.title ?? interface.name)
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        if app.availability == .denied {
            NoAccessState(app: app)
        } else if app.availability == .disconnected, app.network?.lastScan == nil {
            NoNetworkState(app: app)
        } else if !app.hasScanned {
            FirstScanState(app: app)
        } else {
            VStack(spacing: 0) {
                if let progress = app.progress, !progress.isBackground {
                    ScanStrip(progress: progress)
                        .transition(.move(edge: .top).combined(with: .opacity))
                } else if let failure = app.scanFailure {
                    NoticeStrip(text: failure, symbol: "exclamationmark.triangle", tone: .attention)
                } else if !app.newDevices.isEmpty, filter != .new {
                    NewDevicesBanner(app: app)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                if app.visibleDevices.isEmpty, !isForegroundScan {
                    nothingToList
                } else {
                    DeviceTable(app: app, selection: $selection, showsPlaceholders: isForegroundScan)
                }
            }
            .animation(.snappy(duration: 0.3), value: isForegroundScan)
            .animation(.snappy(duration: 0.3), value: app.newDevices.isEmpty)
        }
    }

    @ViewBuilder private var nothingToList: some View {
        let query = app.search.trimmingCharacters(in: .whitespaces)
        if !query.isEmpty {
            EmptyState(
                title: String(format: L("No devices for ‘%@’"), query),
                message: L("Search by name, IP address, MAC address or manufacturer. Is the device switched off? Then look under Offline.")
            ) {
                LargeIconTile(symbol: "magnifyingglass")
            } actions: {
                Button(L("Clear search"), systemImage: "xmark") { app.search = "" }
                if filter != .offline {
                    Button(L("Show offline devices"), systemImage: "circle.slash") {
                        app.search = ""
                        app.show(.offline)
                    }
                }
            }
        } else {
            EmptyState(title: emptyTitle, message: emptyMessage) {
                LargeIconTile(symbol: filterSymbol, tone: .neutral)
            } actions: {
                if filter != .all {
                    Button(L("Show all devices")) { app.show(.all) }
                }
            }
        }
    }

    private var filterSymbol: String {
        switch filter {
        case .all: "list.bullet"
        case .online: "checkmark.circle"
        case .offline: "circle.slash"
        case .new: "star"
        case let .category(category): category.symbol
        }
    }

    private var emptyTitle: String {
        switch filter {
        case .all: L("No devices found")
        case .online: L("No devices online")
        case .offline: L("No devices offline")
        case .new: L("No new devices")
        case let .category(category): String(format: L("Nothing under %@"), category.title)
        }
    }

    private var emptyMessage: String {
        switch filter {
        case .all: L("The scan found nothing on this network. Check the range in Settings and scan again.")
        case .online: L("None of the known devices answered the last scan.")
        case .offline: L("Every known device answered the last scan.")
        case .new: L("Every device on this network has been seen before.")
        case .category: L("The last scan found no device of this kind.")
        }
    }
}

// MARK: - Table

private struct DeviceTable: View {
    @Bindable var app: AppModel
    @Binding var selection: String?
    let showsPlaceholders: Bool

    private var rows: [DeviceRecord] {
        let devices = app.visibleDevices
        guard showsPlaceholders, app.search.isEmpty else { return devices }
        return devices + (0..<5).map(DeviceRecord.placeholder)
    }

    var body: some View {
        Table(rows, selection: $selection, sortOrder: $app.sortOrder) {
            TableColumn(L("Name"), value: \.nameSortKey) { device in
                NameCell(device: device)
            }
            .width(min: 180, ideal: 300)
            TableColumn(L("IP address"), value: \.address) { device in
                cell(device, width: 0.7) {
                    Text(device.address.description)
                        .foregroundStyle(device.isOnline ? .primary : .secondary)
                }
            }
            .width(min: 100, ideal: 130)
            TableColumn(L("MAC address"), value: \.macSortKey) { device in
                cell(device, width: 0.8) {
                    Text(device.mac?.description ?? "")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            .width(min: 130, ideal: 170)
            TableColumn(L("Manufacturer"), value: \.vendorSortKey) { device in
                cell(device, width: 0.55) {
                    if device.isBeingIdentified, device.vendorName == nil, !device.hasPrivateAddress {
                        Skeleton(width: 70)
                    } else {
                        Text(device.vendorTitle).foregroundStyle(.secondary)
                    }
                }
            }
            .width(min: 90, ideal: 130)
            TableColumn(L("Response time"), value: \.responseSortKey) { device in
                cell(device, width: 0.5) {
                    Text(device.responseTime)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .width(min: 80, ideal: 100)
            TableColumn(L("Last seen"), value: \.lastSeen) { device in
                cell(device, width: 0.4) {
                    Text(Format.moment(device.lastSeen).capitalizedFirst).foregroundStyle(.secondary)
                }
            }
            .width(min: 90, ideal: 130)
        }
        .monospacedDigit()
        .contextMenu(forSelectionType: String.self) { ids in
            if let device = app.device(ids.first) { DeviceMenu(app: app, device: device) }
        } primaryAction: { ids in
            if let device = app.device(ids.first) { app.open(device) }
        }
        .onChange(of: selection) { _, id in
            // One click opens the details over the list; a click beside the rows closes them.
            if let device = app.device(id) {
                if app.openedDeviceID != id { app.open(device, tab: app.inspectorTab) }
            } else if id == nil, app.openedDeviceID != nil {
                app.closeInspector()
            }
        }
        .onChange(of: app.openedDeviceID, initial: true) { _, id in
            if selection != id { selection = id }
        }
        .environment(\.defaultMinListRowHeight, 40)
    }

    /// A cell of a real device, or the grey bar of a row that is still to come.
    @ViewBuilder private func cell(_ device: DeviceRecord, width: CGFloat, @ViewBuilder content: () -> some View) -> some View {
        if let index = device.placeholderIndex {
            GeometryReader { proxy in
                Skeleton(width: proxy.size.width * width)
                    .frame(maxHeight: .infinity, alignment: .center)
            }
            .opacity(PlaceholderRow.opacity(index))
        } else {
            content()
        }
    }
}

enum PlaceholderRow {
    /// The rows to come fade out downwards.
    static func opacity(_ index: Int) -> Double {
        [1, 0.8, 0.6, 0.42, 0.26][min(index, 4)]
    }
}

private struct NameCell: View {
    let device: DeviceRecord

    var body: some View {
        if let index = device.placeholderIndex {
            HStack(spacing: 10) {
                Skeleton(width: 8, height: 8, radius: 4)
                Skeleton(width: 26, height: 26, radius: 7)
                Skeleton(width: CGFloat([130, 110, 150, 100, 125][min(index, 4)]))
            }
            .opacity(PlaceholderRow.opacity(index))
        } else {
            HStack(spacing: 10) {
                StatusDot(isOnline: device.isOnline)
                if device.isBeingIdentified {
                    Skeleton(width: 26, height: 26, radius: 7)
                    ProgressView().controlSize(.small)
                    Text(L("Identifying…")).italic().foregroundStyle(.secondary)
                } else {
                    IconTile(symbol: device.kind.symbol, tone: device.tone)
                    Text(device.displayName)
                        .fontWeight(.medium)
                        .foregroundStyle(device.isOnline ? .primary : .secondary)
                        .lineLimit(1)
                    if device.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(L("Favourite"))
                    }
                    if device.isGateway { Badge(text: L("Gateway")) }
                    if device.isThisMac { Badge(text: L("This Mac")) }
                    if device.isNew { Badge(text: L("New"), tone: .attention) }
                }
            }
        }
    }
}

/// What can be done with a device, from the list's context menu and the details.
struct DeviceMenu: View {
    @Bindable var app: AppModel
    let device: DeviceRecord
    /// In the panel of the device itself there is nothing to show.
    var isInInspector = false

    var body: some View {
        if !isInInspector {
            Button(L("Show Details"), systemImage: "info.circle") { app.open(device) }
            Divider()
        }
        Button(L("Ping"), systemImage: "waveform.path.ecg") { app.ping(device) }
        Button(L("Scan Ports"), systemImage: "cable.connector") { app.scanPorts(device) }
        if device.mac != nil, !device.isThisMac {
            Button(L("Wake…"), systemImage: "power") { app.wakeTargetID = device.id }
        }
        Divider()
        Button(L("Copy IP Address"), systemImage: "doc.on.doc") { Pasteboard.copy(device.address.description) }
        if let mac = device.mac {
            Button(L("Copy MAC Address")) { Pasteboard.copy(mac.description) }
        }
        Divider()
        Button(device.isFavorite ? L("Remove from Favourites") : L("Add to Favourites"), systemImage: device.isFavorite ? "star.slash" : "star") {
            app.update(device.id) { $0.isFavorite.toggle() }
        }
        if device.isNew {
            Button(L("Mark as Known"), systemImage: "checkmark") { app.markKnown(device.id) }
        }
        if !device.isOnline {
            Divider()
            Button(L("Forget This Device"), systemImage: "trash", role: .destructive) { app.forget(device.id) }
        }
    }
}

// MARK: - Strips above the list

/// The strip that shows a scan at work: a turning radar, the bar and what is left.
private struct ScanStrip: View {
    let progress: ScanProgress
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 14) {
            RadarMark(size: 22)
            Text(L("Checking addresses")).fontWeight(.medium)
            ScanBar(fraction: progress.fraction)
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                Text(counter(now: timeline.date))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
        }
        .padding(.horizontal, 20)
        .frame(height: 44)
        .background { SweepLight().opacity(reduceMotion ? 0 : 1) }
        .background(Theme.bar)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L("Scan progress"))
        .accessibilityValue(counter(now: .now))
    }

    private func counter(now: Date) -> String {
        let count = String(format: L("%@ of %@"), Format.count(progress.done), Format.count(progress.total))
        guard let remaining = progress.remaining(now: now) else { return count }
        let seconds = max(1, Int(Format.milliseconds(remaining) / 1000))
        return String(format: L("%@ · about %@ s left"), count, Format.count(seconds))
    }
}

/// The progress bar of a scan: a gradient that flows, with a white head that pulses.
private struct ScanBar: View {
    let fraction: Double
    @State private var flows = false
    @State private var pulses = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let width = max(8, proxy.size.width * fraction)
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.skeleton)
                Capsule()
                    .fill(LinearGradient(
                        colors: [Theme.accent, Theme.accent.mix(with: .white, by: 0.35), Theme.accent],
                        startPoint: UnitPoint(x: flows ? 1 : -1, y: 0.5),
                        endPoint: UnitPoint(x: flows ? 2 : 0, y: 0.5)
                    ))
                    .frame(width: width)
                    .shadow(color: Theme.accent.opacity(0.45), radius: 5)
                Circle()
                    .fill(.white)
                    .strokeBorder(Theme.accent, lineWidth: 3)
                    .frame(width: 10, height: 10)
                    .background {
                        Circle()
                            .fill(Theme.accent.opacity(pulses ? 0 : 0.5))
                            .scaleEffect(pulses ? 2.8 : 1)
                    }
                    .offset(x: width - 5)
            }
            .animation(.snappy(duration: 0.35), value: fraction)
        }
        .frame(minWidth: 60, maxWidth: .infinity)
        .frame(height: 8)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.linear(duration: 1.8).repeatForever(autoreverses: false)) { flows = true }
            withAnimation(.easeOut(duration: 1.2).repeatForever(autoreverses: false)) { pulses = true }
        }
        .accessibilityHidden(true)
    }
}

/// A soft band of light that crosses the scan strip over and over.
private struct SweepLight: View {
    @State private var crossed = false

    var body: some View {
        GeometryReader { proxy in
            LinearGradient(colors: [.clear, Theme.accent.opacity(0.10), .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: proxy.size.width * 0.38)
                .offset(x: crossed ? proxy.size.width : -proxy.size.width * 0.38)
        }
        .clipped()
        .allowsHitTesting(false)
        .onAppear {
            withAnimation(.timingCurve(0.4, 0, 0.2, 1, duration: 2.6).repeatForever(autoreverses: false)) { crossed = true }
        }
    }
}

/// A small radar: a sweep that turns and a centre that pings.
struct RadarMark: View {
    var size: CGFloat = 22
    @State private var turns = false
    @State private var pings = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle().fill(Theme.accentTint)
            Circle().strokeBorder(Theme.accent.opacity(0.35), lineWidth: 1.5)
            Circle()
                .fill(AngularGradient(
                    stops: [.init(color: .clear, location: 0), .init(color: .clear, location: 0.7), .init(color: Theme.accent.opacity(0.75), location: 1)],
                    center: .center
                ))
                .rotationEffect(.degrees(turns ? 360 : 0))
            Circle()
                .fill(Theme.accent.opacity(pings ? 0 : 0.55))
                .frame(width: size * 0.18, height: size * 0.18)
                .scaleEffect(pings ? 5 : 1)
            Circle().fill(Theme.accent).frame(width: size * 0.18, height: size * 0.18)
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.linear(duration: 1.6).repeatForever(autoreverses: false)) { turns = true }
            withAnimation(.easeOut(duration: 1.6).repeatForever(autoreverses: false)) { pings = true }
        }
        .accessibilityHidden(true)
    }
}

struct NoticeStrip: View {
    let text: String
    let symbol: String
    var tone: Tone = .accent

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(tone.foreground)
            Text(text).lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .frame(minHeight: 40)
        .background(tone.background)
        .overlay(alignment: .bottom) { Divider() }
    }
}

private struct NewDevicesBanner: View {
    @Bindable var app: AppModel

    private var text: AttributedString {
        let devices = app.newDevices
        let count = devices.count == 1 ? L("1 new device") : String(format: L("%@ new devices"), Format.count(devices.count))
        let names = ListFormatter.localizedString(byJoining: devices.prefix(3).map(\.displayName))
        let since = app.network?.previousScan.map { String(format: L(" since %@"), Format.day($0)) } ?? ""
        var bold = AttributedString(count)
        bold.font = .system(size: 13, weight: .semibold)
        let more = devices.count > 3 ? String(format: L(" and %@ more"), Format.count(devices.count - 3)) : ""
        return bold + AttributedString("\(since): \(names)\(more).")
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "info.circle").foregroundStyle(Theme.accent)
            Text(text).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 8)
            Button(L("Mark all as known")) { app.markAllKnown() }
                .buttonStyle(.plain)
                .fontWeight(.medium)
                .foregroundStyle(Theme.accent)
            Button(L("View")) { app.show(.new) }
                .buttonStyle(.glass)
                .controlSize(.small)
        }
        .padding(.leading, 20)
        .padding(.trailing, 16)
        .frame(height: 40)
        .background(Theme.infoBanner)
        .overlay(alignment: .bottom) { Theme.infoBannerEdge.frame(height: 1) }
    }
}

// MARK: - Empty states

private struct FirstScanState: View {
    @Bindable var app: AppModel

    var body: some View {
        EmptyState(
            title: L("See who is on your network"),
            message: app.scanSubnet.map {
                String(format: L("Seine finds every device on %@ (%@) and shows its name, IP address, manufacturer and open ports."), app.networkTitle, $0.description)
            } ?? L("Seine finds every device on your network and shows its name, IP address, manufacturer and open ports.")
        ) {
            RadarPicture()
        } actions: {
            Button(L("Scan network"), systemImage: "dot.radiowaves.left.and.right") { app.startScan() }
                .buttonStyle(.glassProminent)
                .tint(Theme.accent)
                .keyboardShortcut(.defaultAction)
            Button(L("Other range…")) { app.isAskingForRange = true }
                .buttonStyle(.glass)
        }
        .overlay(alignment: .bottom) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "lock").foregroundStyle(Theme.accent)
                Text(L("macOS asks for access to the local network at the first scan. Choose ‘Allow’ to continue."))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: 440, alignment: .leading)
            .background(Theme.bar, in: .rect(cornerRadius: 10, style: .continuous))
            .padding(.bottom, 28)
        }
    }
}

/// The radar of the first screen: rings, a wedge that sweeps round, and dots that light up
/// as it passes.
private struct RadarPicture: View {
    @State private var turns = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let dots: [(x: CGFloat, y: CGFloat, radius: CGFloat)] = [(138, 52, 5), (58, 72, 4), (150, 128, 4), (82, 160, 4)]

    var body: some View {
        ZStack {
            ForEach([90.0, 62, 34], id: \.self) { radius in
                Circle()
                    .stroke(Theme.accent.opacity(0.28), lineWidth: 1.5)
                    .frame(width: radius * 2, height: radius * 2)
            }
            Circle()
                .fill(AngularGradient(
                    stops: [.init(color: .clear, location: 0), .init(color: .clear, location: 0.82), .init(color: Theme.accent.opacity(0.3), location: 1)],
                    center: .center
                ))
                .frame(width: 180, height: 180)
                .overlay(alignment: .trailing) {
                    Capsule().fill(Theme.accent).frame(width: 90, height: 2)
                }
                .rotationEffect(.degrees(turns ? 315 : -45))
            ForEach(Array(Self.dots.enumerated()), id: \.offset) { index, dot in
                Circle()
                    .fill(Theme.accent.opacity(index == 0 ? 1 : 0.55))
                    .frame(width: dot.radius * 2, height: dot.radius * 2)
                    .position(x: dot.x, y: dot.y)
            }
            Circle().fill(Theme.accent).frame(width: 12, height: 12)
        }
        .frame(width: 200, height: 200)
        .scaleEffect(0.84)
        .frame(width: 168, height: 168)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.linear(duration: 4).repeatForever(autoreverses: false)) { turns = true }
        }
        .accessibilityLabel(L("Network radar"))
    }
}

private struct NoAccessState: View {
    @Bindable var app: AppModel

    var body: some View {
        EmptyState(
            title: L("No access to the local network"),
            message: L("Seine may not look for devices on your network yet. Switch Seine on in System Settings › Privacy & Security › Local Network.")
        ) {
            LargeIconTile(symbol: "lock", tone: .attention)
        } actions: {
            Button(L("Open System Settings"), systemImage: "arrow.up.forward.square") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork") {
                    NSWorkspace.shared.open(url)
                }
            }
            .buttonStyle(.glassProminent)
            .tint(Theme.accent)
            Button(L("Try again"), systemImage: "arrow.clockwise") {
                Task {
                    await app.checkAccess()
                    if app.availability == .connected { app.startScan() }
                }
            }
            .buttonStyle(.glass)
        }
    }
}

private struct NoNetworkState: View {
    @Bindable var app: AppModel

    var body: some View {
        EmptyState(
            title: L("Not connected to a network"),
            message: L("Your Mac is not connected to Wi-Fi or Ethernet. Connect to scan. Your last results are kept.")
        ) {
            LargeIconTile(symbol: "wifi.slash", tone: .neutral)
        } actions: {
            Button(L("Wi-Fi Settings"), systemImage: "wifi") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.wifi-settings-extension") {
                    NSWorkspace.shared.open(url)
                }
            }
            .buttonStyle(.glassProminent)
            .tint(Theme.accent)
        }
    }
}

// MARK: - Other range

/// Asks for the range to scan in place of the Mac's own network.
private struct RangeSheet: View {
    @Bindable var app: AppModel
    @State private var text = ""
    @Environment(\.dismiss) private var dismiss

    private var subnet: Subnet? { Subnet(text.trimmingCharacters(in: .whitespaces)) }

    private var problem: String? {
        guard !text.isEmpty else { return nil }
        guard let subnet else { return L("Type a range such as 192.168.1.0/24.") }
        if subnet.hostCount > Subnet.defaultHostLimit {
            return String(format: L("This range has %@ addresses. Seine scans at most %@ at a time."), Format.count(subnet.hostCount), Format.count(Subnet.defaultHostLimit))
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                Text(L("Scan another range")).font(.headline)
                HelpTip(text: L("An address with the number of network bits after a slash, such as 10.0.0.0/22. The range stays until you choose Automatic in Settings."))
            }
            TextField(L("Range"), text: $text, prompt: Text(verbatim: app.interface?.subnet.description ?? "192.168.1.0/24"))
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
                .onSubmit(scan)
            if let problem {
                Text(problem).font(.callout).foregroundStyle(Theme.failure)
            }
            HStack {
                Spacer()
                Button(L("Cancel"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(L("Scan"), action: scan)
                    .buttonStyle(.glassProminent)
                    .tint(Theme.accent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(subnet == nil || problem != nil)
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear { text = app.settings.customRange?.description ?? "" }
    }

    private func scan() {
        guard let subnet, problem == nil else { return }
        app.settings.customRange = subnet
        dismiss()
        app.startScan()
    }
}

/// A text file for the save panel.
struct TextFile: FileDocument {
    static let readableContentTypes: [UTType] = [.commaSeparatedText, .plainText]
    var text: String

    init(text: String) {
        self.text = text
    }

    init(configuration: ReadConfiguration) throws {
        text = configuration.file.regularFileContents.map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

extension InterfaceKind {
    var title: String {
        switch self {
        case .wifi: L("Wi-Fi")
        case .ethernet: L("Ethernet")
        case .other: L("Network")
        }
    }

    var symbol: String {
        switch self {
        case .wifi: "wifi"
        case .ethernet: "cable.connector"
        case .other: "network"
        }
    }
}
