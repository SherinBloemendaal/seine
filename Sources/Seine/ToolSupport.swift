import SeineKit
import SwiftUI

/// The frame every tool screen shares: its content scrolls in the middle at a readable
/// width, the status bar stays at the bottom.
struct ToolScreen<Content: View>: View {
    let statusLeading: String
    let statusTrailing: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) { content }
                    .frame(maxWidth: Theme.contentMaxWidth, alignment: .leading)
                    .padding(Theme.contentPadding)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            StatusBar(leading: statusLeading, trailing: statusTrailing)
        }
    }
}

/// The field a tool takes its host from, with the tool's icon in front.
struct HostField: View {
    @Binding var text: String
    let symbol: String
    var prompt = L("Host or IP address")
    /// The narrowest the field gets before the row around it has to grow.
    var minWidth: CGFloat = 220
    let submit: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(.secondary)
            TextField(L("Host or IP address"), text: $text, prompt: Text(prompt))
                .textFieldStyle(.plain)
                .onSubmit(submit)
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .frame(minWidth: minWidth, maxWidth: .infinity)
        .background(Theme.card, in: .rect(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.separator, lineWidth: 1)
        }
    }
}

/// A table in a rounded frame, as the tools show their results.
struct ResultFrame<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        Card { VStack(spacing: 0) { content } }
            .clipShape(.rect(cornerRadius: Theme.cardRadius, style: .continuous))
    }
}

/// One line of a result table: its cells side by side at the widths of the header.
struct ResultRow<Content: View>: View {
    var isHeader = false
    var isLast = false
    @ViewBuilder var content: Content

    var body: some View {
        Columns { content }
            .font(isHeader ? .system(size: 11, weight: .semibold) : .system(size: 13))
            .foregroundStyle(isHeader ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
            .monospacedDigit()
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(height: isHeader ? 30 : 40)
            .background(isHeader ? Theme.bar : .clear)
            .overlay(alignment: .bottom) {
                if !isLast { Divider() }
            }
    }
}

extension View {
    /// A cell of a result row that takes this share of the row's width.
    func cell(_ share: CGFloat, alignment: Alignment = .leading) -> some View {
        frame(maxWidth: .infinity, alignment: alignment)
            .layoutValue(key: ColumnShare.self, value: share)
    }
}

private nonisolated struct ColumnShare: LayoutValueKey {
    static let defaultValue: CGFloat = 0
}

/// Lays cells out side by side, each at its share of the width, so the rows of a table line
/// up without measuring one another.
struct Columns: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 600
        let height = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width * $0[ColumnShare.self], height: proposal.height)).height }.max() ?? 0
        return CGSize(width: width, height: proposal.height ?? height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for subview in subviews {
            let width = bounds.width * subview[ColumnShare.self]
            subview.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width
        }
    }
}

/// Turns what was typed into an address: an IPv4 address as it is, a name through DNS.
enum HostResolver {
    enum Failure: Error {
        case empty
        case notFound(String)
    }

    static func resolve(_ text: String) async throws(Failure) -> IPv4Address {
        let host = text.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else { throw .empty }
        if let address = IPv4Address(host) { return address }
        let answer = try? await DNSLookup().query(host, type: .a, timeout: .seconds(4))
        guard let value = answer?.records.first(where: { $0.type == .a })?.value, let address = IPv4Address(value) else {
            throw .notFound(host)
        }
        return address
    }

    static func message(_ failure: Failure) -> String {
        switch failure {
        case .empty: L("Type a host name or an IP address.")
        case let .notFound(host): String(format: L("No address found for ‘%@’."), host)
        }
    }
}
