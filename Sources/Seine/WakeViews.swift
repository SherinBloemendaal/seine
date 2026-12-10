import SeineKit
import SwiftUI

/// Where a magic packet is sent.
enum WakeDestination: Hashable {
    /// Every device of the subnet: what nearly always works.
    case subnet
    /// Every device the Mac can reach directly, on any of its connections.
    case everywhere
    /// The address the device had, for a router that forwards it.
    case device
}

/// The fields of a Wake-on-LAN packet: the MAC address, where it goes and how.
struct WakeForm: View {
    @Bindable var app: AppModel
    /// The device to wake. Nil lets the user type any MAC address.
    let device: DeviceRecord?
    let cancel: (() -> Void)?
    let sent: () -> Void

    @State private var macText = ""
    @State private var destination = WakeDestination.subnet
    @State private var port: UInt16 = 9
    @State private var repeats = true
    @State private var waits = true

    private var mac: MACAddress? {
        MACAddress(macText.trimmingCharacters(in: .whitespaces))
    }

    private func address(of destination: WakeDestination) -> IPv4Address? {
        switch destination {
        case .subnet: app.scanSubnet?.broadcast ?? app.interface?.subnet.broadcast
        case .everywhere: IPv4Address(255, 255, 255, 255)
        case .device: device?.address
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text(L("MAC address")).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                    VStack(alignment: .leading, spacing: 4) {
                        TextField(L("MAC address"), text: $macText, prompt: Text(verbatim: "AA:BB:CC:DD:EE:FF"))
                            .font(.system(.body, design: .monospaced))
                            .textFieldStyle(.roundedBorder)
                            .labelsHidden()
                        if !macText.trimmingCharacters(in: .whitespaces).isEmpty, mac == nil {
                            Text(L("Type a MAC address such as AA:BB:CC:DD:EE:FF."))
                                .font(.callout)
                                .foregroundStyle(Theme.failure)
                        }
                    }
                }
                GridRow {
                    Text(L("Send to")).foregroundStyle(.secondary)
                    Picker(L("Send to"), selection: $destination) {
                        if let broadcast = address(of: .subnet) {
                            Text(String(format: L("Broadcast · %@"), broadcast.description)).tag(WakeDestination.subnet)
                        }
                        Text(String(format: L("Every connection · %@"), "255.255.255.255")).tag(WakeDestination.everywhere)
                        if let device {
                            Text(String(format: L("The device itself · %@"), device.address.description)).tag(WakeDestination.device)
                        }
                    }
                    .labelsHidden()
                }
                GridRow {
                    Text(L("Port")).foregroundStyle(.secondary)
                    Picker(L("Port"), selection: $port) {
                        Text(L("9 (standard)")).tag(UInt16(9))
                        Text(verbatim: "7").tag(UInt16(7))
                        Text(verbatim: "0").tag(UInt16(0))
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                GridRow {
                    Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle(L("Send the packet 3 times"), isOn: $repeats)
                        if device != nil {
                            Toggle(L("Wait until the device comes online (max. 2 min)"), isOn: $waits)
                        }
                    }
                    .toggleStyle(.checkbox)
                }
            }
            HStack(spacing: 8) {
                Spacer()
                if let cancel {
                    Button(L("Cancel"), role: .cancel, action: cancel)
                        .keyboardShortcut(.cancelAction)
                }
                Button(L("Send"), systemImage: "power", action: send)
                    .buttonStyle(.glassProminent)
                    .tint(Theme.accent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(mac == nil || address(of: destination) == nil)
            }
            .padding(.top, 18)
        }
        .onAppear {
            if let mac = device?.mac { macText = mac.description }
            if address(of: .subnet) == nil { destination = .everywhere }
        }
    }

    private func send() {
        guard let mac, let target = address(of: destination) else { return }
        app.sendWake(WakeRequest(
            deviceID: device?.id,
            name: device?.displayName,
            mac: mac,
            destination: target,
            port: port,
            repeats: repeats ? 3 : 1,
            waitsFor: waits ? device?.address : nil
        ))
        sent()
    }
}

/// The sheet that asks how to wake a device.
struct WakeSheet: View {
    @Bindable var app: AppModel
    let device: DeviceRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                IconTile(symbol: "power", size: 40)
                HStack(spacing: 6) {
                    Text(String(format: L("Wake %@"), device.displayName))
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                    HelpTip(text: WakeHelp.text)
                }
            }
            WakeForm(app: app, device: device) {
                app.wakeTargetID = nil
            } sent: {
                app.wakeTargetID = nil
                app.open(device)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 22)
        .padding(.bottom, 20)
        .frame(width: 460)
        .tint(Theme.accent)
    }
}

enum WakeHelp {
    static var text: String {
        L("Wake-on-LAN sends a magic packet that switches a sleeping device on. It only works when Wake-on-LAN is on in the network settings or BIOS of the device.")
    }
}

/// Wake-on-LAN as a tool: the devices that are offline, and any MAC address typed by hand.
struct WakeView: View {
    @Bindable var app: AppModel

    private var sleepers: [DeviceRecord] {
        (app.network?.devices ?? [])
            .filter { !$0.isOnline && $0.mac != nil && !$0.isThisMac }
            .sorted { $0.address < $1.address }
    }

    var body: some View {
        ToolScreen(statusLeading: statusLeading, statusTrailing: "") {
            if let session = app.wake, session.request.deviceID == nil {
                manualResult(session)
            }
            Card {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) {
                        IconTile(symbol: "power")
                        Text(L("Send a magic packet")).fontWeight(.semibold)
                        HelpTip(text: WakeHelp.text)
                    }
                    WakeForm(app: app, device: nil, cancel: nil) {}
                }
                .padding(16)
            }
            .frame(maxWidth: 520)
            if !sleepers.isEmpty {
                Text(L("Offline devices"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.top, 8)
                ResultFrame {
                    ForEach(sleepers) { device in
                        ResultRow(isLast: device.id == sleepers.last?.id) {
                            HStack(spacing: 10) {
                                StatusDot(isOnline: false)
                                IconTile(symbol: device.kind.symbol, tone: .neutral)
                                Text(device.displayName).fontWeight(.medium)
                            }
                            .cell(0.36)
                            Text(device.mac?.description ?? "")
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .cell(0.24)
                            Text(String(format: L("Last seen %@"), Format.day(device.lastSeen)))
                                .foregroundStyle(.secondary)
                                .cell(0.26)
                            Button(L("Wake…"), systemImage: "power") { app.wakeTargetID = device.id }
                                .controlSize(.small)
                                .cell(0.14, alignment: .trailing)
                        }
                    }
                }
            }
        }
        .navigationTitle(L("Wake-on-LAN"))
        .navigationSubtitle(L("Switch a sleeping device on"))
    }

    private var statusLeading: String {
        sleepers.isEmpty ? L("No offline devices with a known MAC address") : String(format: L("%@ offline devices can be woken"), Format.count(sleepers.count))
    }

    @ViewBuilder private func manualResult(_ session: WakeSession) -> some View {
        let request = session.request
        let detail = String(format: L("To %@ via %@, port %@."), request.mac.description, request.destination.description, String(request.port))
        switch session.state {
        case .failed:
            NoticeBlock(kind: .warning, symbol: "exclamationmark.triangle", title: L("The packet could not be sent"), message: L("Check the connection and try again.")) {
                Button(L("Close")) { app.dismissWake() }
            }
            .frame(maxWidth: 520)
        case .sending:
            NoticeBlock(kind: .info, symbol: nil, title: L("Sending the magic packet…"), message: detail) {}
                .frame(maxWidth: 520)
        default:
            NoticeBlock(
                kind: .success,
                symbol: "checkmark.circle",
                title: String(format: L("Magic packet sent %@×"), Format.count(request.repeats)),
                message: detail
            ) {
                Button(L("Close")) { app.dismissWake() }
            }
            .frame(maxWidth: 520)
        }
    }
}
