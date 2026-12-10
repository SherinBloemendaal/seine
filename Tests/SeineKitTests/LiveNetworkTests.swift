import Foundation
import Testing
@testable import SeineKit

/// A scan of the network this Mac is really on. Off by default, because it sends traffic to
/// every address of the local network and its outcome depends on what is plugged in. Run it
/// by hand with `SEINE_LIVE=1 swift test --filter LiveNetworkTests` and read what it prints.
@Suite("The real local network")
struct LiveNetworkTests {
    static let isRequested = ProcessInfo.processInfo.environment["SEINE_LIVE"] == "1"

    @Test("scans the first real interface and prints what it finds", .enabled(if: isRequested, "set SEINE_LIVE=1 to scan the real network"))
    func scan() async throws {
        let interfaces = try await LocalNetwork.interfaces()
        for interface in interfaces {
            print("interface \(interface.name) \(interface.address) \(interface.subnet) mac \(interface.macAddress?.description ?? "-") gateway \(interface.gateway?.description ?? "-")")
        }
        // Nothing larger than a /22: this is a check by hand, not a survey.
        let interface = try #require(interfaces.first { $0.subnet.prefixLength >= 22 && $0.gateway != nil }, "no small local network to scan")

        var options = ScanOptions()
        // Ports are left alone unless asked for: connecting to other people's devices is not
        // something a test does on its own.
        if ProcessInfo.processInfo.environment["SEINE_LIVE_PORTS"] != "1" { options.ports = [] }
        let started = ContinuousClock.now
        let report = await collect(SeineKit.Scanner().scan(interface.subnet, options: options))
        let summary = try #require(report.summary)
        print("scan of \(summary.subnet): \(summary.devicesFound) devices in \(started.duration(to: .now)), ping \(summary.usedPing), arp \(summary.usedARP), \(report.events.count) events")
        for device in report.devices.values.sorted(by: .address) {
            let vendor = switch device.vendor {
            case let .named(name): name
            case .privateAddress: "(private)"
            case nil: "-"
            }
            print([
                device.address.description,
                device.mac?.description ?? "-",
                vendor,
                device.hostname ?? "-",
                device.roundTripTime.map { "\($0)" } ?? "no ping",
                device.isGateway ? "gateway" : "",
                device.isThisMac ? "this Mac" : "",
                device.services.map { "\($0.type) \($0.name)" }.joined(separator: ", "),
                device.openPorts.map { "\($0.port)/\($0.name)" }.joined(separator: " "),
                device.timeToLive.map { "ttl \($0)" } ?? "",
                device.description.map { "upnp \($0.friendlyName ?? "-") / \($0.manufacturer ?? "-") / \($0.modelName ?? "-") / \($0.deviceType ?? "-")" } ?? "",
                "kind \(device.kind.rawValue)",
            ].joined(separator: " | "))
        }

        #expect(summary.usedPing)
        #expect(summary.usedARP)
        #expect(report.devices.values.contains { $0.isThisMac })
        #expect(report.devices.values.contains { $0.isGateway })
        let updates = Dictionary(grouping: report.updated, by: \.address).mapValues(\.count)
        print("most updates for one device: \(updates.values.max() ?? 0)")
    }

    @Test("prints what Bonjour announces for a few seconds", .enabled(if: isRequested, "set SEINE_LIVE=1 to browse the real network"))
    func bonjour() async {
        let listening = Task {
            var sightings: [BonjourSighting] = []
            for await sighting in SystemBonjour().sightings() { sightings.append(sighting) }
            return sightings
        }
        try? await Task.sleep(for: .seconds(4))
        listening.cancel()
        let sightings = await listening.value
        for sighting in sightings {
            print("bonjour \(sighting.address) \(sighting.service.type) \(sighting.service.name) \(sighting.hostname ?? "-")")
        }
        print("bonjour: \(sightings.count) sightings, \(Set(sightings.map(\.address)).count) addresses")
    }

    /// The host a live trace or lookup is aimed at: `SEINE_LIVE_TARGET` when it is set, or
    /// else the gateway, so that nothing leaves the local network unless asked.
    static func target() async throws -> IPv4Address {
        if let text = ProcessInfo.processInfo.environment["SEINE_LIVE_TARGET"] {
            return try #require(IPv4Address(text), "SEINE_LIVE_TARGET is not an IPv4 address")
        }
        let interfaces = try await LocalNetwork.interfaces()
        return try #require(interfaces.compactMap(\.gateway).first, "no gateway to aim at")
    }

    @Test("traces the route to the gateway, or to SEINE_LIVE_TARGET, and prints it", .enabled(if: isRequested, "set SEINE_LIVE=1 to trace over the real network"))
    func trace() async throws {
        let target = try await Self.target()
        var reached: Bool?
        for await event in Traceroute().trace(to: target) {
            switch event {
            case let .hop(hop):
                let times = hop.roundTripTimes.map { $0.map { "\($0)" } ?? "*" }.joined(separator: " ")
                print("trace \(hop.ttl) \(hop.address?.description ?? "*") \(times)\(hop.reachedTarget ? " (target)" : "")")
            case let .hopUpdated(hop):
                print("trace \(hop.ttl) is \(hop.hostname ?? "-")")
            case let .finished(result):
                reached = result
            case let .failed(error):
                Issue.record("the trace failed: \(error)")
            }
        }
        print("trace to \(target): reached \(String(describing: reached))")
        #expect(reached == true)
    }

    @Test("asks the real resolver for the name of the gateway, or of SEINE_LIVE_TARGET, and prints the answer", .enabled(if: isRequested, "set SEINE_LIVE=1 to use the real resolver"))
    func dns() async throws {
        let target = try await Self.target()
        do {
            let answer = try await DNSLookup().query(target.description, type: .ptr, timeout: .seconds(5))
            for record in answer.records {
                print("dns \(record.name) \(record.type) ttl \(record.ttl) \(record.value)")
            }
            print("dns: \(answer.records.count) records in \(answer.duration) from \(answer.resolver ?? "-")")
        } catch {
            // An address without a name is an answer too; only a resolver that fails is not.
            print("dns: \(error)")
            #expect(error == .notFound)
        }
    }

    @Test("prints the details of every real interface", .enabled(if: isRequested, "set SEINE_LIVE=1 to read the real interfaces"))
    func details() async throws {
        for interface in try await LocalNetwork.interfaces() {
            let details = await LocalNetwork.details(for: interface)
            print("details \(details)")
            #expect(details.mtu != nil)
        }
    }
    @Test("asks the real public resolvers for the public address", .enabled(if: isRequested, "set SEINE_LIVE=1 to contact 1.1.1.1"))
    func publicAddress() async throws {
        let address = try await PublicAddress.lookup()
        print("public address \(address)")
        #expect(IPv4Address(address) != nil)
        // Each source on its own, so both are known to work.
        for source in [PublicAddress.Source.cloudflare, .openDNS] {
            let one = try await PublicAddress.lookup(timeout: .seconds(3), sources: [source], client: DNSClient())
            print("public address from \(source.server): \(one)")
            #expect(one == address)
        }
    }

    @Test("asks a real server of choice", .enabled(if: isRequested, "set SEINE_LIVE=1 to contact 9.9.9.9"))
    func chosenServer() async throws {
        let answer = try await DNSLookup().query("one.one.one.one", type: .a, timeout: .seconds(3), server: IPv4Address(9, 9, 9, 9))
        print("chosen server \(answer)")
        #expect(answer.resolver == "9.9.9.9")
        #expect(answer.records.contains { $0.value == "1.1.1.1" })
        // Large enough to be cut off over UDP at many servers; either way it has to arrive whole.
        let large = try await DNSLookup().query("google.com", type: .txt, timeout: .seconds(3), server: IPv4Address(9, 9, 9, 9))
        print("chosen server, \(large.records.count) TXT records")
        #expect(!large.records.isEmpty)
    }

    @Test("prints the local network access on every real interface", .enabled(if: isRequested, "set SEINE_LIVE=1 to probe the real network"))
    func access() async throws {
        for interface in try await LocalNetwork.interfaces() {
            let access = await LocalNetwork.access(on: interface)
            print("access on \(interface.name): \(access)")
        }
    }

    @Test("asks the real gateway for its NetBIOS name", .enabled(if: isRequested, "set SEINE_LIVE=1 to probe the real network"))
    func netBIOS() async throws {
        let name = await NetBIOSNodeStatus().name(of: try await Self.target(), timeout: .seconds(1))
        print("netbios name \(name ?? "none")")
    }
}
