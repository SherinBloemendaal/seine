import Darwin
import Testing
@testable import SeineKit

@Suite("Local network access")
struct LocalNetworkAccessTests {
    static func interface(address: IPv4Address = IPv4Address(192, 168, 1, 20), prefix: Int = 24, gateway: IPv4Address? = IPv4Address(192, 168, 1, 1)) throws -> NetworkInterface {
        let subnet = try #require(Subnet(address: address, prefixLength: prefix))
        return NetworkInterface(name: "en0", address: address, netmask: subnet.netmask, subnet: subnet, macAddress: nil, gateway: gateway)
    }

    @Test("the verdict from the two signs", arguments: [
        (LocalNetworkPath.satisfied, Int32(0), LocalNetworkAccess.allowed),
        // The kernel asked for the address and nobody answered: it did try.
        (.satisfied, EHOSTDOWN, .allowed),
        // What a blocked app sees on the socket, but the system did not name the reason.
        (.satisfied, EHOSTUNREACH, .undetermined),
        (.satisfied, ENETDOWN, .undetermined),
        (.satisfied, EPERM, .undetermined),
        (.deniedByPolicy, 0, .denied),
        (.deniedByPolicy, EHOSTUNREACH, .denied),
        (.unclear, 0, .undetermined),
        (.unclear, EHOSTUNREACH, .undetermined),
    ])
    func verdict(path: LocalNetworkPath, sendError: Int32, expected: LocalNetworkAccess) {
        #expect(LocalNetwork.verdict(path: path, sendError: sendError) == expected)
    }

    @Test("the gateway is tried when it lies in the subnet, or else another address that is not this Mac's")
    func target() throws {
        #expect(LocalNetwork.accessTarget(on: try Self.interface()) == IPv4Address(192, 168, 1, 1))
        #expect(LocalNetwork.accessTarget(on: try Self.interface(gateway: nil)) == IPv4Address(192, 168, 1, 1))
        #expect(LocalNetwork.accessTarget(on: try Self.interface(gateway: IPv4Address(10, 0, 0, 1))) == IPv4Address(192, 168, 1, 1))
        // This Mac is the first address itself.
        #expect(LocalNetwork.accessTarget(on: try Self.interface(address: IPv4Address(192, 168, 1, 1), gateway: nil)) == IPv4Address(192, 168, 1, 2))
        #expect(LocalNetwork.accessTarget(on: try Self.interface(address: IPv4Address(192, 168, 1, 1), gateway: IPv4Address(192, 168, 1, 1))) == IPv4Address(192, 168, 1, 2))
        // A link between two addresses, and an address on its own.
        #expect(LocalNetwork.accessTarget(on: try Self.interface(address: IPv4Address(10, 0, 0, 0), prefix: 31, gateway: nil)) == IPv4Address(10, 0, 0, 1))
        #expect(LocalNetwork.accessTarget(on: try Self.interface(address: IPv4Address(10, 0, 0, 7), prefix: 32, gateway: nil)) == nil)
    }

    @Test("allowed: the way is there and the datagram was taken")
    func allowed() async throws {
        let probe = FakeLocalNetworkProbe(path: .satisfied)
        #expect(await LocalNetwork.access(on: try Self.interface(), probe: probe, timeout: .seconds(1)) == .allowed)
        #expect(probe.pathTargets == [IPv4Address(192, 168, 1, 1)])
        #expect(probe.sendTargets == [IPv4Address(192, 168, 1, 1)])
    }

    @Test("denied: the system names the privacy setting, and then nothing is sent")
    func denied() async throws {
        let probe = FakeLocalNetworkProbe(path: .deniedByPolicy)
        #expect(await LocalNetwork.access(on: try Self.interface(), probe: probe, timeout: .seconds(1)) == .denied)
        #expect(probe.sendTargets.isEmpty)
    }

    @Test("a refused datagram alone is never called denied")
    func noGuess() async throws {
        let probe = FakeLocalNetworkProbe(path: .satisfied, sendError: EHOSTUNREACH)
        #expect(await LocalNetwork.access(on: try Self.interface(), probe: probe, timeout: .seconds(1)) == .undetermined)
    }

    @Test("no clear answer about the way, or no address to try, is undetermined")
    func unclear() async throws {
        let probe = FakeLocalNetworkProbe(path: .unclear)
        #expect(await LocalNetwork.access(on: try Self.interface(), probe: probe, timeout: .seconds(1)) == .undetermined)
        #expect(probe.sendTargets.isEmpty)
        let alone = FakeLocalNetworkProbe(path: .satisfied)
        #expect(await LocalNetwork.access(on: try Self.interface(address: IPv4Address(10, 0, 0, 7), prefix: 32, gateway: nil), probe: alone, timeout: .seconds(1)) == .undetermined)
        #expect(alone.pathTargets.isEmpty)
    }

    @Test("the real probe on the loopback network answers within its timeout and never says denied", .enabled(if: Environment.allowsDatagrams, "this environment forbids UDP sockets"))
    func real() async throws {
        let probe = SystemLocalNetworkProbe()
        let started = ContinuousClock.now
        let path = await probe.path(to: IPv4Address(127, 0, 0, 2), timeout: .seconds(1))
        #expect(started.duration(to: .now) < .seconds(3))
        // Loopback traffic is never subject to the privacy setting.
        #expect(path != .deniedByPolicy)
        if path == .satisfied {
            #expect(probe.sendDatagram(to: IPv4Address(127, 0, 0, 2)) == 0)
        }
        let loopback = try Self.interface(address: IPv4Address(127, 0, 0, 1), prefix: 8, gateway: nil)
        #expect(await LocalNetwork.access(on: loopback) != .denied)
    }
}
