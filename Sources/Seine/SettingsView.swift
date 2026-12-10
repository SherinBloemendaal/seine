import AppKit
import SeineKit
import SwiftUI
import UserNotifications

/// The Settings window: four tabs.
struct SettingsView: View {
    @Bindable var app: AppModel
    @Bindable var updater: AppUpdater
    let notifier: Notifier

    var body: some View {
        TabView {
            Tab(L("General"), systemImage: "gearshape") {
                GeneralSettings(settings: app.settings, updater: updater)
            }
            Tab(L("Scanning"), systemImage: "dot.radiowaves.left.and.right") {
                ScanSettings(app: app)
            }
            Tab(L("Notifications"), systemImage: "bell") {
                NotificationSettings(settings: app.settings, notifier: notifier)
            }
            Tab(L("Advanced"), systemImage: "slider.horizontal.3") {
                AdvancedSettings(app: app)
            }
        }
        .formStyle(.grouped)
        .frame(width: 620)
        .tint(Theme.accent)
    }
}

/// A label with its explanation behind a question mark, for a settings row.
struct TipLabel: View {
    var title: String
    var tip: String

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
            HelpTip(text: tip)
        }
    }
}

private struct GeneralSettings: View {
    @Bindable var settings: AppSettings
    @Bindable var updater: AppUpdater

    var body: some View {
        Form {
            Section(L("Menu bar")) {
                Toggle(isOn: $settings.showsMenuBarItem) {
                    TipLabel(
                        title: L("Show Seine in the menu bar"),
                        tip: L("The menu bar icon shows the last scan, new devices and your favourites, and gets a dot when a new device joined the network.")
                    )
                }
            }
            Section(L("Updates")) {
                Toggle(L("Check for updates automatically"), isOn: $updater.checksAutomatically)
                Toggle(L("Install updates automatically"), isOn: $updater.downloadsAutomatically)
                    .disabled(!updater.checksAutomatically)
                LabeledContent(L("Last checked")) {
                    HStack(spacing: 10) {
                        Text(updater.lastCheck.map { Format.day($0).capitalizedFirst } ?? L("Never"))
                            .foregroundStyle(.secondary)
                        Button(L("Check Now")) { updater.checkForUpdates() }
                            .disabled(!updater.canCheckForUpdates)
                    }
                }
            }
            .disabled(!updater.isAvailable)
            if !updater.isAvailable {
                Section {
                    Label(L("This build of Seine cannot update itself. Download the app from the releases page to get updates."), systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct ScanSettings: View {
    @Bindable var app: AppModel
    @State private var rangeText = ""
    @State private var usesCustomRange = false

    private var settings: AppSettings { app.settings }

    var body: some View {
        @Bindable var settings = app.settings
        Form {
            Section(L("Automatic")) {
                Toggle(L("Scan automatically in the background"), isOn: $settings.scansInBackground)
                Picker(L("Interval"), selection: $settings.scanInterval) {
                    ForEach(ScanInterval.allCases) { Text($0.title).tag($0) }
                }
                .disabled(!settings.scansInBackground)
                LabeledContent {
                    Menu(networksTitle) {
                        Toggle(L("Every network I scanned"), isOn: Binding(
                            get: { settings.backgroundNetworks.isEmpty },
                            set: { if $0 { settings.backgroundNetworks = [] } }
                        ))
                        Divider()
                        ForEach(app.knownNetworks.sorted { $0.name < $1.name }, id: \.key) { network in
                            Toggle(network.name, isOn: Binding(
                                get: { settings.backgroundNetworks.contains(network.key) },
                                set: { isOn in
                                    if isOn { settings.backgroundNetworks.insert(network.key) } else { settings.backgroundNetworks.remove(network.key) }
                                }
                            ))
                        }
                    }
                    .fixedSize()
                } label: {
                    TipLabel(
                        title: L("Only on these networks"),
                        tip: L("The background scan never runs on a network you have not scanned yourself, such as a public network.")
                    )
                }
                .disabled(!settings.scansInBackground)
            }
            Section(L("Range and method")) {
                Picker(selection: $usesCustomRange) {
                    Text(automaticTitle).tag(false)
                    Text(L("Custom")).tag(true)
                } label: {
                    TipLabel(title: L("Range"), tip: rangeTip)
                }
                if usesCustomRange {
                    TextField(L("Custom range"), text: $rangeText, prompt: Text(verbatim: "192.168.1.0/24"))
                        .font(.system(.body, design: .monospaced))
                        .onSubmit(applyRange)
                    if !rangeText.isEmpty, Subnet(rangeText.trimmingCharacters(in: .whitespaces)) == nil {
                        Text(L("Type a range such as 192.168.1.0/24."))
                            .font(.callout)
                            .foregroundStyle(Theme.failure)
                    }
                }
                LabeledContent(L("Methods")) {
                    HStack(spacing: 16) {
                        Toggle(L("ARP"), isOn: $settings.usesARP)
                        Toggle(L("ICMP ping"), isOn: $settings.usesPing)
                        Toggle(L("Bonjour (mDNS)"), isOn: $settings.usesBonjour)
                        Toggle(L("NetBIOS"), isOn: $settings.usesNetBIOS)
                        Toggle(L("UPnP"), isOn: $settings.usesUPnP)
                    }
                    .toggleStyle(.checkbox)
                }
                Picker(L("Timeout per address"), selection: $settings.addressTimeout) {
                    ForEach(AddressTimeout.allCases) { Text($0.title).tag($0) }
                }
                Picker(L("Simultaneous requests"), selection: $settings.requestLimit) {
                    ForEach(RequestLimit.allCases) { Text($0.title).tag($0) }
                }
            }
        }
        .onAppear {
            usesCustomRange = settings.customRange != nil
            rangeText = settings.customRange?.description ?? ""
        }
        .onChange(of: usesCustomRange) { _, isCustom in
            if isCustom { applyRange() } else { settings.customRange = nil }
        }
        .onChange(of: rangeText) { applyRange() }
    }

    private func applyRange() {
        guard usesCustomRange, let subnet = Subnet(rangeText.trimmingCharacters(in: .whitespaces)), subnet.hostCount <= Subnet.defaultHostLimit else { return }
        app.settings.customRange = subnet
    }

    private var automaticTitle: String {
        guard let subnet = app.interface?.subnet else { return L("Automatic") }
        return String(format: L("Automatic (/%@)"), String(subnet.prefixLength))
    }

    private var rangeTip: String {
        guard let subnet = app.scanSubnet else {
            return L("Automatic scans the network your Mac is connected to.")
        }
        return String(
            format: L("Automatic scans the network your Mac is connected to. Now: %@ to %@."),
            subnet.hostRange.lowerBound.description, subnet.hostRange.upperBound.description
        )
    }

    private var networksTitle: String {
        let chosen = app.knownNetworks.filter { settings.backgroundNetworks.contains($0.key) }.map(\.name).sorted()
        if settings.backgroundNetworks.isEmpty || chosen.isEmpty { return L("Every network I scanned") }
        return ListFormatter.localizedString(byJoining: chosen)
    }
}

private struct NotificationSettings: View {
    @Bindable var settings: AppSettings
    let notifier: Notifier
    @State private var status: UNAuthorizationStatus?

    var body: some View {
        Form {
            Section(L("Notify me when")) {
                Toggle(L("A new device joins the network"), isOn: $settings.notifiesNewDevice)
                Toggle(L("A favourite goes offline"), isOn: $settings.notifiesFavoriteOffline)
            }
            if status == .denied {
                Section {
                    LabeledContent {
                        Button(L("Open System Settings")) {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    } label: {
                        Label(L("Notifications for Seine are switched off in System Settings."), systemImage: "bell.slash")
                    }
                }
            }
        }
        .task { status = await notifier.authorizationStatus() }
        .onChange(of: settings.notifiesNewDevice) { askIfNeeded() }
        .onChange(of: settings.notifiesFavoriteOffline) { askIfNeeded() }
    }

    private func askIfNeeded() {
        guard settings.notifiesNewDevice || settings.notifiesFavoriteOffline else { return }
        Task {
            await notifier.requestAuthorization()
            status = await notifier.authorizationStatus()
        }
    }
}

private struct AdvancedSettings: View {
    @Bindable var app: AppModel
    @State private var isConfirmingClear = false

    var body: some View {
        @Bindable var settings = app.settings
        Form {
            Section(L("Details")) {
                Toggle(isOn: $settings.scansPorts) {
                    TipLabel(
                        title: L("Check common ports during a scan"),
                        tip: L("Seine tries a short list of well-known ports on every device it finds, to tell a printer from a NAS or a TV. A full port scan of one device is in its details.")
                    )
                }
            }
            Section(L("History")) {
                LabeledContent {
                    Button(L("Clear History…"), role: .destructive) { isConfirmingClear = true }
                } label: {
                    TipLabel(
                        title: String(format: L("%@ networks remembered"), Format.count(app.knownNetworks.count)),
                        tip: L("Seine keeps the devices of every network you scanned on this Mac, with the names and favourites you set, so it can tell which devices are new. Nothing leaves your Mac.")
                    )
                }
            }
        }
        .confirmationDialog(L("Clear the history of every network?"), isPresented: $isConfirmingClear) {
            Button(L("Clear History"), role: .destructive) { Task { await app.clearHistory() } }
        } message: {
            Text(L("All remembered devices, names and favourites are removed. This cannot be undone."))
        }
    }
}
