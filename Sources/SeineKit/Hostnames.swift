import Darwin
import Dispatch
import Synchronization

/// Finds the name of a device from its address. A protocol so tests need no DNS.
protocol HostnameResolving: Sendable {
    /// The name, or nil when there is none or it did not come in time.
    func hostname(of address: IPv4Address, timeout: Duration) async -> String?
}

/// Reverse DNS through the system resolver (`getnameinfo`), which also asks the router and
/// Bonjour.
struct ReverseDNS: HostnameResolving {
    /// `getnameinfo` blocks its thread and cannot be interrupted. A lookup that is given up on
    /// after its timeout therefore still holds a thread until the resolver gives up too. This
    /// cap keeps a network with a dead DNS server from piling up threads: while this many
    /// lookups are stuck, new ones return without a name at once.
    static let maximumInFlight = 32

    private static let queue = DispatchQueue(label: "SeineKit.reverse-dns", attributes: .concurrent)
    private static let inFlight = Mutex<Int>(0)

    func hostname(of address: IPv4Address, timeout: Duration) async -> String? {
        let admitted = Self.inFlight.withLock { count in
            guard count < Self.maximumInFlight else { return false }
            count += 1
            return true
        }
        guard admitted else { return nil }
        let name = await runBlocking(on: Self.queue, timeout: timeout) {
            defer { Self.inFlight.withLock { $0 -= 1 } }
            return Self.lookUp(address)
        }
        // The outer nil is a timeout or a cancellation, the inner one a host without a name.
        return name ?? nil
    }

    /// The blocking call. `NI_NAMEREQD` makes it fail for a host without a name instead of
    /// handing back the address as text.
    static func lookUp(_ address: IPv4Address) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let status = Sockets.withAddress(address, port: 0) { pointer, length in
            getnameinfo(pointer, length, &buffer, socklen_t(buffer.count), nil, 0, NI_NAMEREQD)
        }
        guard status == 0 else { return nil }
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return Hostname.cleaned(String(decoding: bytes, as: UTF8.self))
    }
}

enum Hostname {
    /// A host name as people write it: without the dot that closes a full DNS name. Nil when
    /// nothing is left.
    static func cleaned(_ name: String) -> String? {
        let trimmed = name.hasSuffix(".") ? String(name.dropLast()) : name
        return trimmed.isEmpty ? nil : trimmed
    }
}
