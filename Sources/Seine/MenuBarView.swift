import AppKit
import SeineKit
import SwiftUI

/// The icon in the menu bar: the radar, with a dot when there are new devices.
struct MenuBarLabel: View {
    let app: AppModel

    var body: some View {
        let hasNews = !app.newDevices.isEmpty
        Image(nsImage: Self.image(hasNews: hasNews))
            .accessibilityLabel(hasNews
                ? String(format: L("Seine: %@ new devices"), Format.count(app.newDevices.count))
                : L("Seine"))
    }

    /// A template image, so the menu bar colors it for light and dark by itself.
    private static func image(hasNews: Bool) -> NSImage {
        let size = NSSize(width: 22, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            let configuration = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
            if let symbol = NSImage(systemSymbolName: "dot.radiowaves.left.and.right", accessibilityDescription: nil)?.withSymbolConfiguration(configuration) {
                let origin = NSPoint(x: (rect.width - symbol.size.width) / 2, y: (rect.height - symbol.size.height) / 2)
                symbol.draw(at: origin, from: .zero, operation: .sourceOver, fraction: 1)
            }
            if hasNews {
                NSColor.black.setFill()
                NSBezierPath(ovalIn: NSRect(x: rect.width - 6, y: rect.height - 6, width: 6, height: 6)).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}

/// The panel under the menu bar icon: the network at a glance, quick actions, the new
/// devices and the favourites.
struct MenuBarView: View {
    @Bindable var app: AppModel
    @Environment(\.openSettings) private var openSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            stats
            actions
            if !app.newDevices.isEmpty {
                sectionLabel(app.network?.previousScan.map { String(format: L("New since %@"), Format.day($0)) } ?? L("New"))
                ForEach(app.newDevices.prefix(4)) { device in
                    row(device, tone: .attention) {
                        Badge(text: L("New"), tone: .attention)
                        Text(device.address.description).font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            }
            if !app.favorites.isEmpty {
                sectionLabel(L("Favourites"))
                ForEach(app.favorites.prefix(6)) { device in
                    row(device, tone: device.isOnline ? .accent : .neutral) {
                        Text(device.isOnline ? device.responseTime : L("Offline"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            }
            Divider().padding(.top, 6)
            HStack(spacing: 8) {
                Button {
                    open()
                } label: {
                    Text(L("Open Seine")).frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .tint(Theme.accent)
                Button(L("Settings"), systemImage: "gearshape") {
                    NSApp.activate()
                    openSettings()
                    dismiss()
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 12)
        }
        .frame(width: 344)
    }

    private func open() {
        MainWindow.show()
        dismiss()
    }

    private var header: some View {
        HStack(spacing: 10) {
            IconTile(symbol: app.interface.flatMap { app.interfaceKinds[$0.id]?.symbol } ?? "wifi.slash", size: 32)
            VStack(alignment: .leading, spacing: 0) {
                Text(app.networkTitle).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if app.isScanning {
                ProgressView().controlSize(.small)
            } else if let last = app.network?.lastScan {
                Text(String(format: L("Scan %@"), Format.time(last)))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    private var subtitle: String {
        guard let interface = app.interface else { return L("Not connected") }
        let kind = app.interfaceKinds[interface.id]?.title ?? interface.name
        return String(format: L("%@ · %@"), kind, app.scanSubnet?.description ?? "")
    }

    private var stats: some View {
        HStack(spacing: 8) {
            stat(L("Online"), app.count(.online))
            stat(L("Offline"), app.count(.offline))
            stat(L("New"), app.count(.new), tone: app.count(.new) > 0 ? .attention : nil)
        }
        .padding(.horizontal, 16)
    }

    private func stat(_ label: String, _ value: Int, tone: Tone? = nil) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
            Text(app.hasScanned ? Format.count(value) : "-")
                .font(.system(size: 17, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(tone.map { AnyShapeStyle($0.foreground) } ?? AnyShapeStyle(.primary))
                .contentTransition(.numericText())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Theme.badge, in: .rect(cornerRadius: 10, style: .continuous))
    }

    private var actions: some View {
        HStack(spacing: 8) {
            action(L("Scan"), "arrow.clockwise") { app.startScan() }
                .disabled(app.isScanning || app.availability != .connected)
            action(L("Ping…"), "waveform.path.ecg") {
                app.openedDeviceID = nil
                app.screen = .ping
                open()
            }
            action(L("Wake…"), "power") {
                app.openedDeviceID = nil
                app.screen = .wake
                open()
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 4)
    }

    private func action(_ title: String, _ symbol: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Label(title, systemImage: symbol).frame(maxWidth: .infinity)
        }
        .buttonStyle(.glass)
        .controlSize(.small)
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 2)
    }

    private func row(_ device: DeviceRecord, tone: Tone, @ViewBuilder trailing: () -> some View) -> some View {
        Button {
            app.open(device)
            open()
        } label: {
            HStack(spacing: 10) {
                IconTile(symbol: device.kind.symbol, tone: tone)
                Text(device.displayName).fontWeight(.medium).lineLimit(1)
                Spacer(minLength: 8)
                trailing()
            }
            .padding(.horizontal, 16)
            .frame(height: 38)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
