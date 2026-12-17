import AppKit
import SeineKit
import SwiftUI

extension Color {
    /// A color that follows the window's light or dark appearance.
    static func dynamic(light: UInt32, dark: UInt32, lightAlpha: Double = 1, darkAlpha: Double = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light, alpha: isDark ? darkAlpha : lightAlpha)
        })
    }

    /// The user's accent color, thinned to a wash over whatever lies under it.
    static func accentWash(light: Double, dark: Double) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor.controlAccentColor.withAlphaComponent(isDark ? dark : light)
        })
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: Double = 1) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }
}

/// The colors and sizes of the design. Surfaces that macOS draws itself (the sidebar, the
/// toolbar, popovers) keep the system's glass; these are for what lies on them.
enum Theme {
    /// The color of icons, links and bars: the accent color the user chose in System
    /// Settings, as buttons and the sidebar get it from macOS.
    static let accent = Color(nsColor: .controlAccentColor)
    /// The fill behind an accent icon.
    static let accentTint = Color.accentWash(light: 0.10, dark: 0.30)
    static let online = Color.dynamic(light: 0x2F9E4F, dark: 0x3FBF63)
    /// Text that says something is good: "Online", a strong signal.
    static let positive = Color.dynamic(light: 0x1B7A3A, dark: 0x58C878)
    static let offlineRing = Color.dynamic(light: 0x8E8E93, dark: 0x8E8E93)
    /// A new device and a warning share one orange.
    static let attention = Color.dynamic(light: 0x8A4100, dark: 0xFFC27A)
    static let attentionTint = Color.dynamic(light: 0xFFE6C4, dark: 0x4A3414)
    static let neutralIcon = Color.dynamic(light: 0x76767C, dark: 0xA9A9AE)
    static let neutralTint = Color.dynamic(light: 0xEEEEF2, dark: 0x34343A)
    static let failure = Color.dynamic(light: 0xA32A08, dark: 0xFF8A66)
    static let failureTint = Color.dynamic(light: 0xFBE6DF, dark: 0x4A2218)

    static let infoBanner = Color.accentWash(light: 0.08, dark: 0.22)
    static let infoBannerEdge = Color.accentWash(light: 0.18, dark: 0.35)

    /// The plain content behind every screen.
    static let content = Color(nsColor: .windowBackgroundColor)
    /// The strip under the toolbar and the status bar: one step off the content.
    static let bar = Color(nsColor: .quaternarySystemFill)
    static let card = Color(nsColor: .controlBackgroundColor)
    static let separator = Color(nsColor: .separatorColor)
    static let skeleton = Color(nsColor: .tertiarySystemFill)
    static let badge = Color(nsColor: .quaternarySystemFill)

    static let cardRadius: CGFloat = 12
    static let contentPadding: CGFloat = 24
    static let contentMaxWidth: CGFloat = 1040
}

/// How an icon tile, a badge or a row is tinted.
enum Tone {
    case accent
    case neutral
    case attention
    case failure
    case positive

    var foreground: Color {
        switch self {
        case .accent: Theme.accent
        case .neutral: Theme.neutralIcon
        case .attention: Theme.attention
        case .failure: Theme.failure
        case .positive: Theme.positive
        }
    }

    var background: Color {
        switch self {
        case .accent: Theme.accentTint
        case .neutral: Theme.neutralTint
        case .attention: Theme.attentionTint
        case .failure: Theme.failureTint
        case .positive: Theme.online.opacity(0.16)
        }
    }
}

/// The small rounded square with an icon that stands before a device, a network or a card title.
struct IconTile: View {
    let symbol: String
    var tone: Tone = .accent
    var size: CGFloat = 26

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
            .fill(tone.background)
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.54, weight: .medium))
                    .foregroundStyle(tone.foreground)
            }
            .accessibilityHidden(true)
    }
}

/// A word in a pill after a name: "Gateway", "This Mac", "New", a record type.
struct Badge: View {
    let text: String
    var tone: Tone = .neutral

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: tone == .neutral ? .regular : .semibold))
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 1)
            .foregroundStyle(tone == .neutral ? AnyShapeStyle(.secondary) : AnyShapeStyle(tone.foreground))
            .background(tone == .neutral ? Theme.badge : tone.background, in: .capsule)
            .fixedSize()
    }
}

/// The dot that says whether a device answers: filled green, or a grey ring.
struct StatusDot: View {
    let isOnline: Bool

    var body: some View {
        Circle()
            .fill(isOnline ? Theme.online : .clear)
            .strokeBorder(isOnline ? .clear : Theme.offlineRing, lineWidth: 1.5)
            .frame(width: 8, height: 8)
            .accessibilityLabel(isOnline ? L("Online") : L("Offline"))
    }
}

/// A grey bar that stands in for text that is still being found out. It breathes, unless the
/// user asked for less motion.
struct Skeleton: View {
    var width: CGFloat?
    var height: CGFloat = 10
    var radius: CGFloat = 5
    @State private var isDim = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(Theme.skeleton)
            .frame(width: width, height: height)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
            .opacity(isDim ? 0.45 : 1)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) { isDim = true }
            }
            .accessibilityHidden(true)
    }
}

/// A white card with a hairline border, as on the info and settings screens.
struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .background(Theme.card, in: .rect(cornerRadius: Theme.cardRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                    .strokeBorder(Theme.separator, lineWidth: 1)
            }
    }
}

/// The picture, heading, text and buttons in the middle of a screen that has nothing to list.
struct EmptyState<Picture: View, Actions: View>: View {
    let title: String
    let message: String
    @ViewBuilder var picture: Picture
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 14) {
            picture
            Text(title)
                .font(.system(size: 22, weight: .semibold))
                .padding(.top, 6)
            Text(message)
                .font(.system(size: 14))
                .lineSpacing(3)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) { actions }
                .controlSize(.large)
                .padding(.top, 6)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 440)
        .padding(.horizontal, 24)
        .padding(.vertical, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The large rounded tile with one icon that heads an empty state.
struct LargeIconTile: View {
    let symbol: String
    var tone: Tone = .accent

    var body: some View {
        RoundedRectangle(cornerRadius: 24, style: .continuous)
            .fill(tone.background)
            .frame(width: 88, height: 88)
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: 38, weight: .regular))
                    .foregroundStyle(tone.foreground)
            }
            .accessibilityHidden(true)
    }
}

/// The line at the bottom of the window: one text left, one right.
struct StatusBar: View {
    let leading: String
    let trailing: String

    var body: some View {
        HStack(spacing: 16) {
            Text(leading)
            Spacer(minLength: 0)
            Text(trailing)
        }
        .font(.system(size: 12))
        .monospacedDigit()
        .lineLimit(1)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 20)
        .frame(height: 32)
        .background(Theme.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

extension DeviceKind {
    var symbol: String {
        switch self {
        case .router: "wifi.router"
        case .computer: "laptopcomputer"
        case .phone: "iphone"
        case .tablet: "ipad"
        case .television: "tv"
        case .speaker: "hifispeaker"
        case .smartHome: "house"
        case .storage: "externaldrive"
        case .printer: "printer"
        case .board: "cpu"
        case .unknown: "questionmark.circle"
        }
    }

    var title: String {
        switch self {
        case .router: L("Router")
        case .computer: L("Computer")
        case .phone: L("Phone")
        case .tablet: L("Tablet")
        case .television: L("TV")
        case .speaker: L("Speaker")
        case .smartHome: L("Smart home")
        case .storage: L("Storage")
        case .printer: L("Printer")
        case .board: L("Single-board computer")
        case .unknown: L("Unknown")
        }
    }
}

extension DeviceCategory {
    var symbol: String {
        switch self {
        case .computers: "laptopcomputer"
        case .phonesAndTablets: "iphone"
        case .mediaAndAudio: "tv"
        case .smartHome: "house"
        case .networkAndStorage: "wifi.router"
        case .printers: "printer"
        case .unknown: "questionmark.circle"
        }
    }

    var title: String {
        switch self {
        case .computers: L("Computers")
        case .phonesAndTablets: L("Phones & tablets")
        case .mediaAndAudio: L("Media & audio")
        case .smartHome: L("Smart home")
        case .networkAndStorage: L("Network & storage")
        case .printers: L("Printers")
        case .unknown: L("Unknown")
        }
    }
}

/// How numbers, times and durations are written everywhere in the app.
nonisolated enum Format {
    /// A round trip time: "<1 ms", "8 ms", "1.2 s".
    static func responseTime(_ duration: Duration?) -> String {
        guard let duration else { return "-" }
        return responseTime(milliseconds: milliseconds(duration))
    }

    static func responseTime(milliseconds: Double) -> String {
        if milliseconds < 1 { return L("<1 ms") }
        if milliseconds < 1000 {
            return String(format: L("%@ ms"), milliseconds.formatted(.number.precision(.fractionLength(0))))
        }
        return String(format: L("%@ s"), (milliseconds / 1000).formatted(.number.precision(.fractionLength(1))))
    }

    /// A time with one decimal, as the tools show it: "9.6 ms".
    static func preciseTime(_ duration: Duration) -> String {
        String(format: L("%@ ms"), milliseconds(duration).formatted(.number.precision(.fractionLength(1))))
    }

    static func milliseconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15
    }

    static func seconds(_ duration: Duration) -> String {
        String(format: L("%@ s"), (milliseconds(duration) / 1000).formatted(.number.precision(.fractionLength(1))))
    }

    /// When something was last seen: "Now", "Today 13:18", "Yesterday 21:40", "3 Dec 18:12".
    static func moment(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        if now.timeIntervalSince(date) < 90 { return L("Now") }
        return day(date, now: now, calendar: calendar)
    }

    /// The same without "Now": for the time of a scan.
    static func day(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(date, inSameDayAs: now) { return String(format: L("today %@"), time) }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return String(format: L("yesterday %@"), time)
        }
        return date.formatted(.dateTime.day().month(.abbreviated).hour().minute())
    }

    static func time(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    static func count(_ number: Int) -> String {
        number.formatted(.number)
    }
}

extension String {
    /// The first letter in upper case, for a text that starts a line.
    var capitalizedFirst: String {
        prefix(1).uppercased() + dropFirst()
    }
}

@MainActor
enum Pasteboard {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

extension KindEvidence {
    /// What the guess of a device's kind rests on, for the details.
    var title: String {
        switch self {
        case .role: L("Its place in the network")
        case .name: L("Its name")
        case .services: L("Its services")
        case .description: L("What it says about itself (UPnP)")
        case .manufacturer: L("Its manufacturer")
        case .openPorts: L("Its open ports")
        case .system: L("How it answers a ping")
        case .privateAddress: L("Private MAC address (a guess)")
        }
    }
}
