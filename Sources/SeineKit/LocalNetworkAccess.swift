import Darwin
import Dispatch
import Network

/// Whether macOS lets this app talk to devices on the local network (Privacy & Security,
/// Local Network in System Settings).
public enum LocalNetworkAccess: Sendable {
    /// Traffic to the local network gets through.
    case allowed
    /// The system says in so many words that the user has switched local network access off
    /// for this app.
    case denied
    /// It cannot be told: the user has not answered the system's question yet, the network
    /// is down, or the signs contradict each other.
    case undetermined
}

/// What the system says about the way to an address on the local network.
enum LocalNetworkPath: Hashable, Sendable {
    /// There is a way and this app may use it.
    case satisfied
    /// There is none, and the reason the system gives is that local network access is off.
    case deniedByPolicy
    /// Anything else: no answer in time, or no way for another reason.
    case unclear
}

/// Tries the local network. A protocol so the verdict can be tested without a network.
protocol LocalNetworkProbing: Sendable {
    /// Asks the system for the way to `target`, without sending anything.
    func path(to target: IPv4Address, timeout: Duration) async -> LocalNetworkPath

    /// Sends one tiny UDP datagram to `target`. Zero when the system took it, or else the
    /// `errno` value it refused with.
    func sendDatagram(to target: IPv4Address) -> Int32
}

extension LocalNetwork {
    /// Tells whether the Local Network privacy setting of macOS blocks this app on the
    /// network of `interface`.
    ///
    /// Two things are tried on an address of that network (the gateway when there is one).
    /// First the system is asked for the way there, which sends nothing; a blocked app is
    /// told that there is none because local network access was denied. Then one UDP datagram
    /// of one byte is sent to the discard port, which a blocked app sees refused with "no
    /// route to host".
    ///
    /// - `denied` is only said when the system itself names the privacy setting as the reason.
    /// - `allowed` is only said when the way is there and the datagram was taken.
    /// - Everything else is `undetermined`: this never guesses.
    ///
    /// Asking is itself local network traffic. The first time an app does any, macOS shows its
    /// permission question; until the user has answered it, the outcome is `undetermined`.
    public static func access(on interface: NetworkInterface) async -> LocalNetworkAccess {
        await access(on: interface, probe: SystemLocalNetworkProbe(), timeout: .seconds(1))
    }

    static func access(on interface: NetworkInterface, probe: any LocalNetworkProbing, timeout: Duration) async -> LocalNetworkAccess {
        guard let target = accessTarget(on: interface) else { return .undetermined }
        let path = await probe.path(to: target, timeout: timeout)
        switch path {
        case .deniedByPolicy: return .denied
        case .unclear: return .undetermined
        case .satisfied: break
        }
        guard !Task.isCancelled else { return .undetermined }
        return verdict(path: path, sendError: probe.sendDatagram(to: target))
    }

    /// The address on the network of `interface` to try: its gateway when that lies in the
    /// subnet, or else the first address of the subnet that is not this Mac's own. Nil for a
    /// subnet without another address.
    static func accessTarget(on interface: NetworkInterface) -> IPv4Address? {
        let hosts = interface.subnet.hostRange
        if let gateway = interface.gateway, hosts.contains(gateway), gateway != interface.address { return gateway }
        let first = hosts.lowerBound
        if first != interface.address { return first }
        guard first < hosts.upperBound else { return nil }
        return IPv4Address(rawValue: first.rawValue + 1)
    }

    /// The verdict from the two signs. Pure.
    ///
    /// The datagram can also be refused for reasons that have nothing to do with privacy.
    /// "Host is down" is one that says the kernel did try: it asked for the address on the
    /// wire and nobody answered. Any other refusal next to a way that is said to be there
    /// means the signs contradict each other, and that is not a verdict.
    static func verdict(path: LocalNetworkPath, sendError: Int32) -> LocalNetworkAccess {
        switch path {
        case .deniedByPolicy: .denied
        case .unclear: .undetermined
        case .satisfied: sendError == 0 || sendError == EHOSTDOWN ? .allowed : .undetermined
        }
    }
}

/// Tries the real network.
struct SystemLocalNetworkProbe: LocalNetworkProbing {
    private static let queue = DispatchQueue(label: "SeineKit.local-network-access")
    /// The discard port: whoever listens there throws away what arrives.
    private static let port: UInt16 = 9

    func path(to target: IPv4Address, timeout: Duration) async -> LocalNetworkPath {
        // A UDP "connection" sends nothing by itself. Starting it only makes the system work
        // out the way to the address, with every rule that applies to this app.
        let connection = NWConnection(host: NWEndpoint.Host(target.description), port: NWEndpoint.Port(integerLiteral: Self.port), using: .udp)
        let outcome = OneShot<LocalNetworkPath>()
        connection.stateUpdateHandler = { [weak connection] state in
            let isDenied = connection?.currentPath?.unsatisfiedReason == .localNetworkDenied
            switch state {
            case .ready:
                outcome.fulfil(.satisfied)
            case .waiting, .failed:
                outcome.fulfil(isDenied ? .deniedByPolicy : .unclear)
            default:
                if isDenied { outcome.fulfil(.deniedByPolicy) }
            }
        }
        connection.start(queue: Self.queue)
        Self.queue.asyncAfter(deadline: .now() + timeout.dispatchInterval) { outcome.fulfil(.unclear) }
        let path = await withTaskCancellationHandler {
            await outcome.value()
        } onCancel: {
            outcome.fulfil(.unclear)
        }
        connection.cancel()
        return path
    }

    func sendDatagram(to target: IPv4Address) -> Int32 {
        let descriptor: Int32
        switch Sockets.open(type: SOCK_DGRAM, protocol: IPPROTO_UDP) {
        case let .success(opened): descriptor = opened
        case let .failure(error): return error.code
        }
        defer { close(descriptor) }
        let datagram: [UInt8] = [0]
        return Sockets.withAddress(target, port: Self.port) { destination, length in
            // Connecting first makes the kernel check the way before anything is sent; a
            // blocked app is refused at one of the two.
            guard connect(descriptor, destination, length) == 0 else { return errno }
            return send(descriptor, datagram, datagram.count, 0) == datagram.count ? 0 : errno
        }
    }
}
