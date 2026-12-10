import SeineKit
import SwiftUI

/// Traceroute: the routers between this Mac and a host, with three timings each.
struct TracerouteView: View {
    @Bindable var app: AppModel
    @State private var host = "1.1.1.1"
    @State private var maxHops = 30
    @State private var hops: [TraceHop] = []
    @State private var isRunning = false
    @State private var reached: Bool?
    @State private var problem: String?
    @State private var startedAt: Date?
    @State private var run: Task<Void, Never>?

    var body: some View {
        ToolScreen(statusLeading: statusLeading, statusTrailing: startedAt.map { String(format: L("Started %@"), Format.time($0)) } ?? "") {
            HStack(spacing: 8) {
                HostField(text: $host, symbol: "point.bottomleft.forward.to.point.topright.scurvepath", submit: start)
                Picker(L("Maximum hops"), selection: $maxHops) {
                    ForEach([10, 15, 20, 30, 64], id: \.self) { count in
                        Text(String(format: L("Max. %@ hops"), Format.count(count))).tag(count)
                    }
                }
                .labelsHidden()
                .fixedSize()
                .disabled(isRunning)
                if isRunning {
                    Button(L("Stop"), systemImage: "stop.fill", action: stop)
                        .buttonStyle(.glass)
                        .controlSize(.large)
                } else {
                    Button(hops.isEmpty ? L("Trace") : L("Again"), systemImage: hops.isEmpty ? "play.fill" : "arrow.clockwise", action: start)
                        .buttonStyle(.glassProminent)
                        .tint(Theme.accent)
                        .controlSize(.large)
                        .keyboardShortcut(.defaultAction)
                }
            }
            if let problem {
                NoticeStrip(text: problem, symbol: "exclamationmark.triangle", tone: .attention)
                    .clipShape(.rect(cornerRadius: 10, style: .continuous))
            }
            if !hops.isEmpty || isRunning {
                ResultFrame {
                    ResultRow(isHeader: true) {
                        Text(L("Hop")).cell(0.06)
                        Text(L("Host")).cell(0.28)
                        Text(L("IP address")).cell(0.16)
                        Text(verbatim: "1").cell(0.10, alignment: .trailing)
                        Text(verbatim: "2").cell(0.10, alignment: .trailing)
                        Text(verbatim: "3").cell(0.10, alignment: .trailing)
                        Text(L("Average")).padding(.leading, 16).cell(0.20)
                    }
                    ForEach(hops) { hop in
                        row(hop, isLast: hop.id == hops.last?.id && !isRunning)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                    if isRunning {
                        ResultRow(isLast: true) {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text(L("Waiting for the next hop…")).foregroundStyle(.secondary)
                            }
                            .cell(1)
                        }
                    }
                }
                .animation(.snappy(duration: 0.25), value: hops.count)
            }
            if let silent = hops.first(where: { $0.address == nil }), !isRunning {
                Text(String(format: L("Hop %@ does not answer; that is normal with many providers and does not mean the connection is broken."), Format.count(silent.ttl)))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle(L("Traceroute"))
        .navigationSubtitle(L("Route from this Mac to a host"))
        .toolbar {
            ToolbarItem {
                Button(L("Copy"), systemImage: "doc.on.doc") { Pasteboard.copy(report) }
                    .labelStyle(.titleAndIcon)
                    .disabled(hops.isEmpty)
            }
        }
        .onDisappear(perform: stop)
        .onAppear {
            guard !app.traceTarget.isEmpty else { return }
            host = app.traceTarget
            app.traceTarget = ""
            start()
        }
    }

    // MARK: Rows

    private func average(_ hop: TraceHop) -> Duration? {
        let times = hop.roundTripTimes.compactMap { $0 }
        guard !times.isEmpty else { return nil }
        return times.reduce(.zero, +) / times.count
    }

    /// The bars share one scale: the slowest hop fills two thirds of its cell.
    private var scale: Double {
        let slowest = hops.compactMap(average).map(Format.milliseconds).max() ?? 0
        return max(slowest * 1.5, 1)
    }

    private func row(_ hop: TraceHop, isLast: Bool) -> some View {
        ResultRow(isLast: isLast) {
            Text(Format.count(hop.ttl)).foregroundStyle(.secondary).cell(0.06)
            Group {
                if hop.address == nil {
                    Text(L("No answer")).italic().foregroundStyle(.secondary)
                } else if let name = hop.hostname {
                    Text(name).fontWeight(.medium)
                } else {
                    Text(verbatim: "-").foregroundStyle(.secondary)
                }
            }
            .cell(0.28)
            Text(hop.address?.description ?? "*")
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.secondary)
                .cell(0.16)
            ForEach(0..<3, id: \.self) { index in
                Text(hop.roundTripTimes.indices.contains(index) ? hop.roundTripTimes[index].map(Format.preciseTime) ?? "*" : "")
                    .cell(0.10, alignment: .trailing)
            }
            HStack(spacing: 8) {
                if let average = average(hop) {
                    GeometryReader { proxy in
                        Capsule()
                            .fill(Theme.accent)
                            .frame(width: max(4, proxy.size.width * Format.milliseconds(average) / scale), height: 6)
                            .frame(maxHeight: .infinity, alignment: .center)
                            .animation(.snappy, value: scale)
                    }
                    .frame(maxWidth: 110)
                    Text(Format.preciseTime(average))
                } else {
                    Text(L("Timeout")).foregroundStyle(.secondary)
                }
            }
            .padding(.leading, 16)
            .cell(0.20)
        }
    }

    // MARK: Running

    private var statusLeading: String {
        if isRunning { return String(format: L("Tracing · %@ hops"), Format.count(hops.count)) }
        guard let reached else { return L("Not started") }
        let last = hops.last.flatMap(average).map(Format.preciseTime)
        let hopsText = String(format: L("%@ hops"), Format.count(hops.count))
        if reached { return [L("Done"), hopsText, last].compactMap { $0 }.joined(separator: " · ") }
        return [L("Host not reached"), hopsText].joined(separator: " · ")
    }

    private func start() {
        stop()
        problem = nil
        hops = []
        reached = nil
        isRunning = true
        startedAt = .now
        var options = TraceOptions()
        options.maxHops = maxHops
        run = Task {
            defer { isRunning = false }
            let target: IPv4Address
            do throws(HostResolver.Failure) {
                target = try await HostResolver.resolve(host)
            } catch {
                problem = HostResolver.message(error)
                return
            }
            for await event in Traceroute().trace(to: target, options: options) {
                guard !Task.isCancelled else { return }
                switch event {
                case let .hop(hop):
                    hops.append(hop)
                case let .hopUpdated(hop):
                    if let index = hops.firstIndex(where: { $0.id == hop.id }) { hops[index] = hop }
                case let .finished(didReach):
                    reached = didReach
                case .failed:
                    problem = L("Seine could not send the probes. Check the connection and try again.")
                }
            }
        }
    }

    private func stop() {
        run?.cancel()
        run = nil
        isRunning = false
    }

    private var report: String {
        hops.map { hop in
            let times = hop.roundTripTimes.map { $0.map(Format.preciseTime) ?? "*" }.joined(separator: "  ")
            return "\(hop.ttl)  \(hop.hostname ?? "-")  \(hop.address?.description ?? "*")  \(times)"
        }
        .joined(separator: "\n")
    }
}
