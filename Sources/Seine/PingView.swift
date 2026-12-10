import SeineKit
import SwiftUI

/// The controls and results of a ping: used in the panel beside the list and as a tool.
struct PingPanel: View {
    @Bindable var session: PingSession
    /// The known device at the pinged address, to offer waking it when nothing answers.
    var device: DeviceRecord?
    var wake: ((DeviceRecord) -> Void)?

    private var statistics: PingStatistics { session.statistics }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                HostField(text: $session.host, symbol: "waveform.path.ecg", minWidth: 80, submit: session.start)
                Picker(L("Duration"), selection: $session.mode) {
                    ForEach(PingMode.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .disabled(session.isRunning)
                if session.isRunning {
                    Button(L("Stop"), systemImage: "stop.fill", action: session.stop)
                        .fixedSize()
                } else {
                    Button(L("Start"), systemImage: "play.fill", action: session.start)
                        .buttonStyle(.glassProminent)
                        .tint(Theme.accent)
                        .disabled(session.host.trimmingCharacters(in: .whitespaces).isEmpty)
                        .fixedSize()
                }
            }
            if let problem = session.problem {
                NoticeBlock(kind: .warning, symbol: "exclamationmark.triangle", title: L("The ping did not start"), message: problem) {}
            }
            if statistics.sent > 0 {
                results
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.snappy(duration: 0.25), value: session.hasNoAnswer)
    }

    @ViewBuilder private var results: some View {
        let address = session.target?.description ?? session.host
        if session.hasNoAnswer {
            HStack(spacing: 8) {
                StatTile(label: L("Sent"), value: Format.count(statistics.sent))
                StatTile(label: L("Received"), value: Format.count(statistics.received))
                StatTile(label: L("Loss"), value: percent(statistics.lossFraction), tone: .failure)
            }
        } else {
            HStack(spacing: 8) {
                StatTile(label: L("Min"), value: statistics.minimum.map(Format.preciseTime) ?? "-")
                StatTile(label: L("Avg."), value: statistics.average.map(Format.preciseTime) ?? "-")
                StatTile(label: L("Max"), value: statistics.maximum.map(Format.preciseTime) ?? "-")
                StatTile(label: L("Loss"), value: percent(statistics.lossFraction), tone: statistics.lost == 0 ? .positive : .failure)
            }
        }
        PingChart(samples: session.samples)
        LogBox(samples: session.samples, address: address)
        if session.hasNoAnswer {
            if let device, device.mac != nil, !device.isThisMac, let wake {
                NoticeBlock(
                    kind: .warning,
                    symbol: "power",
                    title: String(format: L("No answer from %@"), address),
                    message: L("The device is probably switched off. Try to wake it.")
                ) {
                    Button(L("Send Wake-on-LAN"), systemImage: "power") { wake(device) }
                        .buttonStyle(.glassProminent)
                        .tint(Theme.accent)
                }
            } else {
                NoticeBlock(
                    kind: .warning,
                    symbol: "exclamationmark.triangle",
                    title: String(format: L("No answer from %@"), address),
                    message: L("The host is switched off, does not exist, or does not answer pings.")
                ) {}
            }
        } else {
            HStack {
                Text(String(format: L("%@ sent · %@ received"), Format.count(statistics.sent), Format.count(statistics.received)))
                Spacer()
                Text(L("Interval 1 s"))
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
    }

    private func percent(_ fraction: Double) -> String {
        fraction.formatted(.percent.precision(.fractionLength(0)))
    }
}

/// Ping as a tool: any host, not only a device from the list.
struct PingView: View {
    @Bindable var app: AppModel

    private var session: PingSession { app.toolPing }

    private var device: DeviceRecord? {
        guard let target = session.target else { return nil }
        return app.network?.devices.first { $0.address == target }
    }

    var body: some View {
        ToolScreen(statusLeading: statusLeading, statusTrailing: session.target?.description ?? "") {
            PingPanel(session: session, device: device) { app.wakeTargetID = $0.id }
                .frame(maxWidth: 640, alignment: .leading)
        }
        .navigationTitle(L("Ping"))
        .navigationSubtitle(L("Check whether a host answers"))
        .onDisappear { session.stop() }
    }

    private var statusLeading: String {
        if session.isRunning { return String(format: L("Pinging · %@ sent"), Format.count(session.statistics.sent)) }
        guard session.statistics.sent > 0 else { return L("Not started") }
        return String(format: L("%@ sent · %@ received"), Format.count(session.statistics.sent), Format.count(session.statistics.received))
    }
}
