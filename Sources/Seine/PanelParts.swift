import SwiftUI

/// A number with its label in a small tile: the totals of a ping.
struct StatTile: View {
    let label: String
    let value: String
    var tone: Tone?

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 17, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundStyle(tone.map { AnyShapeStyle($0.foreground) } ?? AnyShapeStyle(.primary))
                .contentTransition(.numericText())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Theme.badge, in: .rect(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// The response times of the last minute as bars. An answer that did not come is a short red
/// bar on the baseline.
struct PingChart: View {
    let samples: [PingSample]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The top of the scale: the first round number above the slowest answer.
    private var ceiling: Double {
        let slowest = samples.compactMap(\.milliseconds).max() ?? 0
        return [10, 20, 50, 100, 200, 500, 1000, 2000, 5000].first { $0 >= slowest } ?? 10000
    }

    private var caption: String {
        samples.contains { $0.milliseconds != nil } ? L("Response time per second") : L("No answer yet")
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(caption)
                Spacer()
                Text(Format.responseTime(milliseconds: ceiling))
            }
            .padding(.bottom, 6)
            GeometryReader { proxy in
                HStack(alignment: .bottom, spacing: 2) {
                    ForEach(samples) { sample in
                        Group {
                            if let milliseconds = sample.milliseconds {
                                UnevenRoundedRectangle(topLeadingRadius: 2, topTrailingRadius: 2)
                                    .fill(Theme.accent)
                                    .frame(height: max(3, proxy.size.height * min(1, milliseconds / ceiling)))
                            } else {
                                RoundedRectangle(cornerRadius: 2).fill(Theme.failure).frame(height: 4)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.1, anchor: .bottom).combined(with: .opacity))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .animation(.snappy(duration: 0.3), value: samples.count)
                .animation(.snappy(duration: 0.3), value: ceiling)
            }
            .frame(height: 72)
            .overlay(alignment: .bottom) { Divider() }
            HStack {
                Text(String(format: L("%@ s ago"), Format.count(max(samples.count, 1))))
                Spacer()
                Text(L("now"))
            }
            .padding(.top, 4)
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .monospacedDigit()
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(Theme.badge, in: .rect(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(caption)
    }
}

/// The last lines of a ping, in the type of a terminal.
struct LogBox: View {
    let samples: [PingSample]
    let address: String
    var lines = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(samples.suffix(lines)) { sample in
                Text(PingLog.line(sample, address: address))
                    .foregroundStyle(sample.milliseconds == nil ? AnyShapeStyle(Theme.failure) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(height: 19)
            }
        }
        .font(.system(size: 11, design: .monospaced))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Theme.card, in: .rect(cornerRadius: 10, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.separator, lineWidth: 1) }
        .textSelection(.enabled)
    }
}

/// A colored block with a heading, a text and buttons: a warning, a result, a tip.
struct NoticeBlock<Actions: View>: View {
    enum Kind {
        case warning
        case info
        case success

        var background: Color {
            switch self {
            case .warning: Theme.attentionTint
            case .info: Theme.infoBanner
            case .success: Tone.positive.background
            }
        }

        var foreground: Color {
            switch self {
            case .warning: Theme.attention
            case .info: Theme.accent
            case .success: Theme.positive
            }
        }
    }

    let kind: Kind
    /// Nil shows a spinner: something is going on.
    let symbol: String?
    let title: String
    let message: String
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Group {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 15, weight: .medium)).foregroundStyle(kind.foreground)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.semibold)
                Text(message)
                    .font(.system(size: 12))
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) { actions }
                    .controlSize(.small)
                    .padding(.top, 8)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(kind.background, in: .rect(cornerRadius: 12, style: .continuous))
    }
}
