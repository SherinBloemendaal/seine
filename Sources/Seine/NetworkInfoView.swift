import SeineKit
import SwiftUI

/// Network info: what this Mac knows about its own connection, in four cards.
struct NetworkInfoView: View {
    @Bindable var app: AppModel
    @State private var details: NetworkDetails?
    @State private var updatedAt: Date?
    @State private var internetTime: Duration?
    @State private var internetChecked = false
    @State private var publicAddress: String?
    @State private var publicAddressFailed = false
    @State private var isLoadingPublicAddress = false
    @State private var isRefreshing = false

    /// The server the Internet card pings to see whether the outside world answers.
    private static let probe = IPv4Address(1, 1, 1, 1)

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: 380), spacing: 16, alignment: .top)]
    }

    var body: some View {
        ToolScreen(statusLeading: statusLeading, statusTrailing: updatedAt.map { String(format: L("Updated %@"), Format.time($0)) } ?? "") {
            if app.interface == nil {
                EmptyState(
                    title: L("Not connected to a network"),
                    message: L("Your Mac is not connected to Wi-Fi or Ethernet.")
                ) {
                    LargeIconTile(symbol: "wifi.slash", tone: .neutral)
                } actions: {}
            } else {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                    InfoCard(title: L("This Mac"), symbol: "laptopcomputer", rows: macRows)
                    if details?.kind == .wifi {
                        InfoCard(title: L("Wi-Fi"), symbol: "wifi", labelWidth: 130, rows: wifiRows)
                    } else {
                        InfoCard(title: details?.hardwarePortName ?? L("Connection"), symbol: "cable.connector", labelWidth: 130, rows: linkRows)
                    }
                    InfoCard(title: L("DNS and DHCP"), symbol: "globe", rows: dnsRows)
                    InfoCard(title: L("Internet"), symbol: "arrow.up.forward.square", rows: internetRows) {
                        if publicAddress == nil {
                            Button(L("Show Public IP")) { showPublicAddress() }
                                .buttonStyle(.glass)
                                .controlSize(.small)
                                .disabled(isLoadingPublicAddress)
                        }
                    }
                }
            }
        }
        .navigationTitle(L("Network Info"))
        .navigationSubtitle(updatedAt.map { String(format: L("%@ · updated %@"), app.networkTitle, Format.time($0)) } ?? app.networkTitle)
        .toolbar {
            ToolbarItem {
                Button(L("Copy All"), systemImage: "doc.on.doc") { Pasteboard.copy(report) }
                    .labelStyle(.titleAndIcon)
                    .disabled(details == nil)
            }
            ToolbarSpacer(.fixed)
            ToolbarItem {
                Button(L("Refresh"), systemImage: "arrow.clockwise") { Task { await refresh() } }
                    .labelStyle(.titleAndIcon)
                    .buttonStyle(.glassProminent)
                    .tint(Theme.accent)
                    .disabled(isRefreshing)
                    .keyboardShortcut("r")
            }
        }
        .task(id: app.interface?.id) { await refresh() }
    }

    private var statusLeading: String {
        guard let interface = app.interface else { return L("Offline") }
        let kind = app.interfaceKinds[interface.id]?.title ?? interface.name
        return String(format: L("%@ connected to %@"), kind, app.networkTitle)
    }

    private func refresh() async {
        guard let interface = app.interface else {
            details = nil
            return
        }
        isRefreshing = true
        defer { isRefreshing = false }
        details = await LocalNetwork.details(for: interface)
        updatedAt = .now
        var options = PingOptions()
        options.count = 1
        var time: Duration?
        for await event in Pinger().ping(Self.probe, options: options) {
            if case let .reply(_, roundTripTime, _, _) = event { time = roundTripTime }
        }
        internetTime = time
        internetChecked = true
    }

    private func showPublicAddress() {
        isLoadingPublicAddress = true
        publicAddressFailed = false
        Task {
            defer { isLoadingPublicAddress = false }
            do {
                publicAddress = try await PublicAddress.lookup()
            } catch {
                publicAddressFailed = true
            }
        }
    }

    // MARK: Rows

    private var macRows: [InfoRow] {
        guard let details else { return [] }
        let kind = details.kind.map(\.title)
        return [
            InfoRow(L("Interface"), [details.interfaceName, kind].compactMap { $0 }.joined(separator: " · ")),
            InfoRow(L("IPv4 address"), details.address?.description, copies: true),
            InfoRow(L("Subnet mask"), details.netmask?.description),
            InfoRow(L("Router"), details.gateway?.description, copies: true),
            InfoRow(L("IPv6 address"), details.ipv6Addresses.first, isMonospaced: true, copies: true),
            InfoRow(L("MAC address"), details.macAddress?.description, isMonospaced: true, copies: true),
        ]
    }

    private var wifiRows: [InfoRow] {
        guard let details else { return [] }
        var channel: String?
        if let number = details.wifiChannel {
            let parts = [Format.count(number), details.wifiBand?.title, details.wifiChannelWidth.map { String(format: L("%@ MHz"), Format.count($0)) }]
            channel = parts.compactMap { $0 }.joined(separator: " · ")
        }
        var signal = InfoRow(L("Signal"), details.wifiRSSI.map { String(format: L("%@ dBm"), Self.signed($0)) })
        if let rssi = details.wifiRSSI {
            signal.note = rssi >= -60 ? L("Good") : rssi >= -72 ? L("Fair") : L("Weak")
            signal.noteTone = rssi >= -60 ? .positive : rssi >= -72 ? .neutral : .attention
        }
        return [
            InfoRow(L("Network"), details.wifiSSID ?? app.networkTitle),
            InfoRow(L("Channel"), channel),
            signal,
            InfoRow(L("Noise"), details.wifiNoise.map { String(format: L("%@ dBm"), Self.signed($0)) }),
            InfoRow(L("Link speed"), details.wifiTransmitRate.map { String(format: L("%@ Mbit/s"), $0.formatted(.number.precision(.fractionLength(0)))) }),
            InfoRow(L("Security"), details.wifiSecurity?.title),
        ]
    }

    private var linkRows: [InfoRow] {
        guard let details else { return [] }
        return [
            InfoRow(L("Port"), details.hardwarePortName),
            InfoRow(L("Link speed"), details.linkSpeed.map { String(format: L("%@ Mbit/s"), Format.count($0 / 1_000_000)) }),
            InfoRow(L("Broadcast"), details.broadcast?.description),
        ]
    }

    private var dnsRows: [InfoRow] {
        guard let details else { return [] }
        var lease: String?
        if let start = details.dhcpLeaseStart, let length = details.dhcpLeaseDuration {
            let end = start.addingTimeInterval(Format.milliseconds(length) / 1000)
            lease = end > .now
                ? String(format: L("In %@"), Duration.seconds(end.timeIntervalSinceNow).formatted(.units(allowed: [.days, .hours, .minutes], width: .abbreviated, maximumUnitCount: 2)))
                : L("Expired")
        }
        return [
            InfoRow(L("DNS servers"), details.dnsServers.isEmpty ? nil : details.dnsServers.joined(separator: ", "), copies: true),
            InfoRow(L("Search domain"), details.searchDomains.isEmpty ? nil : details.searchDomains.joined(separator: ", ")),
            InfoRow(L("DHCP server"), details.dhcpServer?.description),
            InfoRow(L("Lease expires"), lease),
        ]
    }

    private var internetRows: [InfoRow] {
        var address = InfoRow(L("Public IP"), publicAddress ?? (isLoadingPublicAddress ? L("Looking up…") : publicAddressFailed ? L("Could not be found") : L("Hidden")), copies: publicAddress != nil)
        address.isDimmed = publicAddress == nil
        var connection = InfoRow(L("Connection"), internetChecked ? (internetTime != nil ? L("Online") : L("No answer")) : nil)
        connection.valueTone = internetTime != nil ? .positive : nil
        return [
            address,
            connection,
            InfoRow(L("Response time"), internetTime.map { String(format: L("%@ to %@"), Format.responseTime($0), Self.probe.description) }),
            InfoRow(L("MTU"), details?.mtu.map(String.init)),
        ]
    }

    /// A number with a real minus sign, as signal strengths are written.
    private static func signed(_ value: Int) -> String {
        value < 0 ? "\u{2212}" + Format.count(-value) : Format.count(value)
    }

    private var report: String {
        let cards: [(String, [InfoRow])] = [
            (L("This Mac"), macRows),
            (details?.kind == .wifi ? L("Wi-Fi") : L("Connection"), details?.kind == .wifi ? wifiRows : linkRows),
            (L("DNS and DHCP"), dnsRows),
            (L("Internet"), internetRows.filter { $0.label != L("Public IP") || publicAddress != nil }),
        ]
        return cards.map { title, rows in
            ([title] + rows.compactMap { row in row.value.map { "\(row.label): \($0)" + (row.note.map { " (\($0))" } ?? "") } }).joined(separator: "\n")
        }
        .joined(separator: "\n\n")
    }
}

/// One label and value of an info card.
struct InfoRow: Identifiable {
    var label: String
    var value: String?
    var isMonospaced = false
    var copies = false
    /// A word after the value in its own color, such as "Good".
    var note: String?
    var noteTone: Tone = .positive
    var valueTone: Tone?
    var isDimmed = false

    var id: String { label }

    init(_ label: String, _ value: String?, isMonospaced: Bool = false, copies: Bool = false) {
        self.label = label
        self.value = value
        self.isMonospaced = isMonospaced
        self.copies = copies
    }
}

struct InfoCard<Accessory: View>: View {
    let title: String
    let symbol: String
    var labelWidth: CGFloat = 110
    let rows: [InfoRow]
    @ViewBuilder var accessory: Accessory

    init(title: String, symbol: String, labelWidth: CGFloat = 110, rows: [InfoRow], @ViewBuilder accessory: () -> Accessory = { EmptyView() }) {
        self.title = title
        self.symbol = symbol
        self.labelWidth = labelWidth
        self.rows = rows
        self.accessory = accessory()
    }

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    IconTile(symbol: symbol)
                    Text(title).fontWeight(.semibold)
                    Spacer(minLength: 8)
                    accessory
                }
                .padding(.bottom, 8)
                ForEach(rows) { row in
                    HStack(spacing: 10) {
                        Text(row.label)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .frame(width: labelWidth, alignment: .leading)
                        HStack(spacing: 4) {
                            Text(row.value ?? "-")
                                .font(row.isMonospaced ? .system(size: 12, design: .monospaced) : .system(size: 13))
                                .fontWeight(row.valueTone == nil ? .regular : .medium)
                                .foregroundStyle(valueStyle(row))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                            if let note = row.note {
                                Text(verbatim: "· \(note)").fontWeight(.medium).foregroundStyle(row.noteTone.foreground)
                            }
                        }
                        Spacer(minLength: 0)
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
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 10)
        }
    }

    private func valueStyle(_ row: InfoRow) -> AnyShapeStyle {
        if let tone = row.valueTone { return AnyShapeStyle(tone.foreground) }
        return row.value == nil || row.isDimmed ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary)
    }
}

extension WiFiBand {
    var title: String {
        switch self {
        case .ghz2: L("2.4 GHz")
        case .ghz5: L("5 GHz")
        case .ghz6: L("6 GHz")
        }
    }
}

extension WiFiSecurity {
    var title: String {
        switch self {
        case .open: L("None")
        case .wep: L("WEP")
        case .wpaPersonal: L("WPA Personal")
        case .wpa2Personal: L("WPA2 Personal")
        case .wpa3Personal: L("WPA3 Personal")
        case .wpaEnterprise: L("WPA Enterprise")
        case .wpa2Enterprise: L("WPA2 Enterprise")
        case .wpa3Enterprise: L("WPA3 Enterprise")
        case .owe: L("Enhanced Open")
        case .unknown: L("Unknown")
        }
    }
}
