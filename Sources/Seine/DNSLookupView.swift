import SeineKit
import SwiftUI

/// DNS lookup: the records of a name, or the name of an address.
struct DNSLookupView: View {
    @Bindable var app: AppModel
    @State private var host = ""
    @State private var kind = RecordChoice.all
    @State private var server = ServerChoice.system
    @State private var records: [DNSRecord] = []
    @State private var summary: String?
    @State private var duration: Duration?
    @State private var problem: String?
    @State private var isRunning = false
    @State private var hasRun = false
    @State private var run: Task<Void, Never>?

    enum RecordChoice: String, CaseIterable, Identifiable {
        case a = "A", aaaa = "AAAA", mx = "MX", txt = "TXT", ptr = "PTR", all

        var id: String { rawValue }
        var title: String { self == .all ? L("All") : rawValue }
        var types: [DNSRecordType] {
            switch self {
            case .a: [.a]
            case .aaaa: [.aaaa]
            case .mx: [.mx]
            case .txt: [.txt]
            case .ptr: [.ptr]
            case .all: [.a, .aaaa, .cname, .mx, .ns, .txt]
            }
        }
    }

    enum ServerChoice: Hashable {
        case system
        case router
        case cloudflare
        case google
        case quad9
    }

    private func address(of choice: ServerChoice) -> IPv4Address? {
        switch choice {
        case .system: nil
        case .router: app.interface?.gateway
        case .cloudflare: IPv4Address(1, 1, 1, 1)
        case .google: IPv4Address(8, 8, 8, 8)
        case .quad9: IPv4Address(9, 9, 9, 9)
        }
    }

    var body: some View {
        ToolScreen(
            statusLeading: hasRun && !isRunning ? countText : (isRunning ? L("Looking up…") : L("Not started")),
            statusTrailing: duration.map(Format.responseTime) ?? ""
        ) {
            HStack(spacing: 8) {
                HostField(text: $host, symbol: "globe", prompt: L("Name or IP address"), submit: start)
                Picker(L("Record type"), selection: $kind) {
                    ForEach(RecordChoice.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Picker(L("Server"), selection: $server) {
                    Text(L("Server: system")).tag(ServerChoice.system)
                    if let gateway = app.interface?.gateway {
                        Text(String(format: L("Server: router (%@)"), gateway.description)).tag(ServerChoice.router)
                    }
                    Text(verbatim: "Cloudflare (1.1.1.1)").tag(ServerChoice.cloudflare)
                    Text(verbatim: "Google (8.8.8.8)").tag(ServerChoice.google)
                    Text(verbatim: "Quad9 (9.9.9.9)").tag(ServerChoice.quad9)
                }
                .labelsHidden()
                .fixedSize()
                Button(L("Look Up"), systemImage: "magnifyingglass", action: start)
                    .buttonStyle(.glassProminent)
                    .tint(Theme.accent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isRunning || host.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let problem {
                NoticeStrip(text: problem, symbol: "exclamationmark.triangle", tone: .attention)
                    .clipShape(.rect(cornerRadius: 10, style: .continuous))
            }
            if !records.isEmpty {
                ResultFrame {
                    ResultRow(isHeader: true) {
                        Text(L("Name")).cell(0.30)
                        Text(L("Type")).cell(0.10)
                        Text(L("Value")).cell(0.44)
                        Text(L("TTL")).cell(0.16, alignment: .trailing)
                    }
                    ForEach(Array(records.enumerated()), id: \.offset) { index, record in
                        ResultRow(isLast: index == records.count - 1) {
                            Text(record.name).fontWeight(.medium).cell(0.30)
                            Badge(text: record.type.title).cell(0.10)
                            Text(value(record))
                                .font(.system(size: 12, design: .monospaced))
                                .textSelection(.enabled)
                                .cell(0.44)
                            Text(String(format: L("%@ s"), Format.count(record.ttl)))
                                .foregroundStyle(.secondary)
                                .cell(0.16, alignment: .trailing)
                        }
                    }
                }
                HStack(spacing: 16) {
                    if let summary { Text(summary) }
                    if let device = linkedDevice {
                        HStack(spacing: 4) {
                            Text(L("Linked device:"))
                            Button(device.displayName) {
                                app.open(device)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(Theme.accent)
                        }
                    }
                }
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            }
        }
        .navigationTitle(L("DNS Lookup"))
        .navigationSubtitle(L("Look up names and addresses"))
        .toolbar {
            ToolbarItem {
                Button(L("Copy"), systemImage: "doc.on.doc") {
                    Pasteboard.copy(records.map { "\($0.name)\t\($0.type.title)\t\(value($0))\t\($0.ttl)" }.joined(separator: "\n"))
                }
                .labelStyle(.titleAndIcon)
                .disabled(records.isEmpty)
            }
        }
        .onDisappear { run?.cancel() }
    }

    private func value(_ record: DNSRecord) -> String {
        record.priority.map { "\($0) \(record.value)" } ?? record.value
    }

    private var countText: String {
        records.count == 1 ? L("1 record found") : String(format: L("%@ records found"), Format.count(records.count))
    }

    /// The known device one of the found addresses belongs to.
    private var linkedDevice: DeviceRecord? {
        let addresses = Set(records.filter { $0.type == .a }.compactMap { IPv4Address($0.value) } + [IPv4Address(host.trimmingCharacters(in: .whitespaces))].compactMap { $0 })
        return app.network?.devices.first { addresses.contains($0.address) }
    }

    private func start() {
        let name = host.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        run?.cancel()
        problem = nil
        isRunning = true
        let chosen = address(of: server)
        let choice = kind
        run = Task {
            defer { isRunning = false }
            let clock = ContinuousClock()
            let began = clock.now
            var found: [DNSRecord] = []
            var resolver: String?
            var failure: DNSError?
            // An address has no records of its own: its name is what can be looked up.
            var questions: [(String, DNSRecordType)] = IPv4Address(name) != nil ? [(name, .ptr)] : choice.types.map { (name, $0) }
            if choice == .ptr, IPv4Address(name) == nil { questions = [(name, .a)] }
            var index = 0
            while index < questions.count {
                let (question, type) = questions[index]
                index += 1
                guard !Task.isCancelled else { return }
                do throws(DNSError) {
                    let answer = try await DNSLookup().query(question, type: type, timeout: .seconds(4), server: chosen)
                    resolver = resolver ?? answer.resolver
                    for record in answer.records where !found.contains(record) {
                        found.append(record)
                        // With All, and with PTR for a name, the addresses found are looked up in reverse too.
                        if record.type == .a, choice == .all || choice == .ptr, IPv4Address(name) == nil, !questions.contains(where: { $0.0 == record.value }) {
                            questions.append((record.value, .ptr))
                        }
                    }
                } catch {
                    if case .cancelled = error { return }
                    failure = failure ?? error
                }
            }
            if choice == .ptr, IPv4Address(name) == nil { found.removeAll { $0.type != .ptr } }
            records = found
            hasRun = true
            duration = clock.now - began
            if found.isEmpty {
                summary = nil
                problem = switch failure {
                case .timeout: L("The server did not answer in time.")
                case .invalidName: String(format: L("‘%@’ is not a valid name."), name)
                case .failed: L("The lookup failed. Check the connection and try again.")
                default: String(format: L("No records found for ‘%@’."), name)
                }
            } else {
                let time = Format.responseTime(clock.now - began)
                summary = resolver.map { String(format: L("%@ · answer in %@ via %@"), countText, time, $0) }
                    ?? String(format: L("%@ · answer in %@"), countText, time)
            }
        }
    }
}

extension DNSRecordType {
    var title: String {
        switch self {
        case .a: "A"
        case .ns: "NS"
        case .cname: "CNAME"
        case .soa: "SOA"
        case .ptr: "PTR"
        case .mx: "MX"
        case .txt: "TXT"
        case .aaaa: "AAAA"
        case .srv: "SRV"
        }
    }
}
