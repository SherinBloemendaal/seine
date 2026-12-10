import Darwin
import Dispatch
import Synchronization

/// What a device says about itself when it is asked over multicast DNS.
struct MDNSIdentity: Equatable, Sendable {
    /// Its own name, such as `iPhone.local`.
    var hostname: String?
    /// The types of the services it offers, such as `_airplay._tcp`.
    var serviceTypes: [String] = []

    var isEmpty: Bool { hostname == nil && serviceTypes.isEmpty }
}

/// Asks one device for its name and its services. A protocol so tests need no network.
protocol MDNSAsking: Sendable {
    /// Nil when the device says nothing in time, or the task is cancelled.
    func identity(of address: IPv4Address, timeout: Duration) async -> MDNSIdentity?
}

/// Writes the two questions and reads the answers. Pure: the reader only looks at the bytes
/// it is given.
///
/// Browsing only hears what a device announces by itself. A phone announces little or
/// nothing, but most answer when asked directly: "which name belongs to your address?" and
/// "which services do you have?". Both go straight to the device's port 5353, with the wish
/// for an answer to this socket alone (RFC 6762, section 5.4), so nothing is multicast.
enum MDNSProbe {
    static let port: UInt16 = 5353
    /// The internet class with the bit that asks for a unicast answer.
    static let unicastAnswer: UInt16 = 0x8001
    static let pointer: UInt16 = 12
    static let typeOfTypes = "_services._dns-sd._udp.local"
    /// The most service types taken from one device. Far above what a real one offers.
    static let maximumTypes = 64

    /// The name a reverse lookup of the address asks for: `145.0.20.10.in-addr.arpa`.
    static func reverseName(of address: IPv4Address) -> String {
        address.octets.reversed().map(String.init).joined(separator: ".") + ".in-addr.arpa"
    }

    static func nameQuery(for address: IPv4Address, id: UInt16) -> [UInt8]? {
        DNSMessage.query(id: id, question: DNSQuestion(name: reverseName(of: address), type: pointer, recordClass: unicastAnswer))
    }

    static func typesQuery(id: UInt16) -> [UInt8]? {
        DNSMessage.query(id: id, question: DNSQuestion(name: typeOfTypes, type: pointer, recordClass: unicastAnswer))
    }

    /// The pointer records in the answer with this number, as owner and target. Nil when the
    /// bytes are not that answer.
    private static func pointers(in bytes: [UInt8], id: UInt16) -> [(owner: String, target: String)]? {
        guard let message = DNSMessage.parse(bytes), message.isResponse, message.id == id, message.responseCode == 0 else { return nil }
        return message.answers.compactMap { answer in
            guard answer.type == pointer, let parsed = DNSRecordData.parse(type: .ptr, in: bytes, at: answer.data) else { return nil }
            return (answer.name.lowercased(), parsed.value)
        }
    }

    /// The name the device gives for its address. Nil when the bytes are not the answer to the
    /// name question, or hold no name.
    static func hostname(in bytes: [UInt8], id: UInt16, address: IPv4Address) -> String? {
        let wanted = reverseName(of: address)
        guard let name = pointers(in: bytes, id: id)?.first(where: { $0.owner == wanted })?.target else { return nil }
        return Hostname.cleaned(name)
    }

    /// The service types the device lists, sorted, without the `.local` they end in. Nil when
    /// the bytes are not the answer to the types question.
    static func serviceTypes(in bytes: [UInt8], id: UInt16) -> [String]? {
        guard let records = pointers(in: bytes, id: id) else { return nil }
        var types: Set<String> = []
        for record in records where record.owner == typeOfTypes {
            var type = (Hostname.cleaned(record.target) ?? "").lowercased()
            if type.hasSuffix(".local") { type.removeLast(6) }
            let parts = type.split(separator: ".")
            guard parts.count == 2, parts[0].hasPrefix("_"), parts[1] == "_tcp" || parts[1] == "_udp" else { continue }
            types.insert(type)
            if types.count == maximumTypes { break }
        }
        return types.sorted()
    }
}

/// Asks over a real UDP socket that never blocks, as `NetBIOSNodeStatus` does.
struct SocketMDNS: MDNSAsking {
    private static let queue = DispatchQueue(label: "SeineKit.mdns")
    /// How long the list of services is waited for once the name is in.
    private static let grace: DispatchTimeInterval = .milliseconds(300)

    /// The port the questions go to. Only a test asks another one.
    var port = MDNSProbe.port

    private final class Collected: Sendable {
        struct State {
            var identity = MDNSIdentity()
            var hasName = false
            var hasTypes = false
        }

        let state = Mutex(State())

        var identity: MDNSIdentity? {
            state.withLock { $0.identity.isEmpty ? nil : $0.identity }
        }
    }

    func identity(of address: IPv4Address, timeout: Duration) async -> MDNSIdentity? {
        let nameID = UInt16.random(in: 1 ..< .max)
        let typesID = nameID + 1
        guard !Task.isCancelled,
              let nameQuery = MDNSProbe.nameQuery(for: address, id: nameID),
              let typesQuery = MDNSProbe.typesQuery(id: typesID),
              case let .success(descriptor) = Sockets.open(type: SOCK_DGRAM, protocol: IPPROTO_UDP)
        else { return nil }
        // Connected, so that only this device can answer on this socket.
        let isSent = Sockets.withAddress(address, port: port) { destination, length in
            connect(descriptor, destination, length) == 0
                && send(descriptor, nameQuery, nameQuery.count, 0) == nameQuery.count
                && send(descriptor, typesQuery, typesQuery.count, 0) == typesQuery.count
        }
        guard isSent else {
            close(descriptor)
            return nil
        }

        let collected = Collected()
        let outcome = OneShot<MDNSIdentity?>()
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: Self.queue)
        let end: @Sendable () -> Void = {
            outcome.fulfil(collected.identity)
            source.cancel()
        }
        source.setEventHandler {
            var buffer = [UInt8](repeating: 0, count: 4096)
            let count = recv(descriptor, &buffer, buffer.count, 0)
            // A refusal ("nothing listens on that port") ends the wait at once.
            if count < 0 {
                if errno != EAGAIN { end() }
                return
            }
            let bytes = Array(buffer.prefix(count))
            let (hasName, hasTypes) = collected.state.withLock { state in
                if let name = MDNSProbe.hostname(in: bytes, id: nameID, address: address) {
                    state.identity.hostname = name
                    state.hasName = true
                }
                if let types = MDNSProbe.serviceTypes(in: bytes, id: typesID) {
                    state.identity.serviceTypes = types
                    state.hasTypes = true
                }
                return (state.hasName, state.hasTypes)
            }
            if hasName && hasTypes {
                end()
            } else if hasName || hasTypes {
                // A device that answered one question answers the other soon or not at all.
                Self.queue.asyncAfter(deadline: .now() + Self.grace, execute: end)
            }
        }
        // The only place the socket is closed, so it happens exactly once.
        source.setCancelHandler { close(descriptor) }
        source.resume()
        Self.queue.asyncAfter(deadline: .now() + timeout.dispatchInterval, execute: end)
        return await withTaskCancellationHandler {
            await outcome.value()
        } onCancel: {
            outcome.fulfil(nil)
            source.cancel()
        }
    }
}
