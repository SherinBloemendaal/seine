import SeineKit
import SwiftUI

/// The main window: the sidebar with the network, the filters and the tools, and beside it
/// the screen that was chosen there.
struct ContentView: View {
    @Bindable var app: AppModel

    var body: some View {
        NavigationSplitView {
            Sidebar(app: app)
                .navigationSplitViewColumnWidth(min: 210, ideal: 232, max: 300)
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.content)
        }
        .sheet(item: wakeTarget) { device in
            WakeSheet(app: app, device: device)
        }
        .task { app.start() }
    }

    private var wakeTarget: Binding<DeviceRecord?> {
        Binding(
            get: { app.device(app.wakeTargetID) },
            set: { app.wakeTargetID = $0?.id }
        )
    }

    @ViewBuilder private var detail: some View {
        switch app.screen {
        case let .devices(filter):
            DeviceListView(app: app, filter: filter)
        case .networkInfo: NetworkInfoView(app: app)
        case .ping: PingView(app: app)
        case .traceroute: TracerouteView(app: app)
        case .dns: DNSLookupView(app: app)
        case .wake: WakeView(app: app)
        }
    }
}

private struct Sidebar: View {
    @Bindable var app: AppModel

    private var selection: Binding<Screen?> {
        Binding(
            get: { app.screen },
            set: { screen in
                guard let screen else { return }
                app.openedDeviceID = nil
                app.screen = screen
            }
        )
    }

    var body: some View {
        List(selection: selection) {
            Section(L("Overview")) {
                row(.devices(.all), L("All devices"), "list.bullet", count: app.hasScanned ? app.count(.all) : nil)
                row(.devices(.online), L("Online"), "checkmark.circle", count: app.hasScanned ? app.count(.online) : nil)
                row(.devices(.offline), L("Offline"), "circle.slash", count: app.hasScanned ? app.count(.offline) : nil)
                row(.devices(.new), L("New"), "star", count: app.hasScanned ? app.count(.new) : nil, highlightsCount: true)
            }
            if app.hasScanned {
                Section(L("Categories")) {
                    ForEach(DeviceCategory.allCases, id: \.self) { category in
                        row(.devices(.category(category)), category.title, category.symbol, count: app.count(.category(category)))
                    }
                }
            }
            Section(L("Tools")) {
                row(.networkInfo, L("Network info"), "info.circle")
                row(.ping, L("Ping"), "waveform.path.ecg")
                row(.traceroute, L("Traceroute"), "point.bottomleft.forward.to.point.topright.scurvepath")
                row(.dns, L("DNS lookup"), "globe")
                row(.wake, L("Wake-on-LAN"), "power")
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            NetworkPicker(app: app)
                .padding(.horizontal, 10)
                .padding(.bottom, 6)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            SettingsLink {
                Label {
                    Text(L("Settings"))
                } icon: {
                    Image(systemName: "slider.horizontal.3").foregroundStyle(.tint)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
    }

    private func row(_ screen: Screen, _ title: String, _ symbol: String, count: Int? = nil, highlightsCount: Bool = false) -> some View {
        Label(title, systemImage: symbol)
            .badge(count.map { number in
                highlightsCount && number > 0
                    ? Text(Format.count(number)).foregroundStyle(Theme.attention).fontWeight(.semibold)
                    : Text(Format.count(number))
            })
            .tag(screen)
    }
}

/// The button at the top of the sidebar that names the network and lets the user pick
/// another of the Mac's connections.
private struct NetworkPicker: View {
    @Bindable var app: AppModel

    var body: some View {
        Menu {
            Picker(L("Network"), selection: $app.selectedInterfaceID) {
                ForEach(app.interfaces) { interface in
                    Text(verbatim: "\(app.networkName(interface)) (\(interface.subnet))").tag(Optional(interface.id))
                }
            }
            .pickerStyle(.inline)
            if app.settings.customRange != nil {
                Divider()
                Button(L("Back to the automatic range")) { app.settings.customRange = nil }
            }
            Divider()
            Button(L("Other range…")) {
                app.show(.all)
                app.isAskingForRange = true
            }
        } label: {
            HStack(spacing: 10) {
                IconTile(symbol: symbol)
                VStack(alignment: .leading, spacing: 0) {
                    Text(app.interface == nil ? L("No network") : app.networkTitle)
                        .fontWeight(.semibold)
                        .lineLimit(1)
                    Text(app.scanSubnet?.description ?? L("Not connected"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .frame(height: 44)
            .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 12, style: .continuous))
        .accessibilityLabel(String(format: L("Choose network: %@"), app.networkTitle))
    }

    private var symbol: String {
        guard let interface = app.interface else { return "wifi.slash" }
        return app.interfaceKinds[interface.id]?.symbol ?? "network"
    }
}
