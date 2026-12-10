import Darwin
import Dispatch

/// Asks a device for its NetBIOS name. A protocol so tests need no network.
protocol NetBIOSResolving: Sendable {
    /// The name, or nil when the device does not answer in time, has none, or the task is
    /// cancelled.
    func name(of address: IPv4Address, timeout: Duration) async -> String?
}

/// Builds the NetBIOS question "which names do you have?" (a node status request, RFC 1002)
/// and reads the answer. Pure: the reader only looks at the bytes it is given and never reads
/// past them, whatever lengths and counts they claim.
enum NetBIOS {
    /// The UDP port of the NetBIOS name service.
    static let port: UInt16 = 137
    /// The record type of a node status request and its answer ("NBSTAT").
    static let nodeStatus: UInt16 = 0x21

    /// One node status request: a header with one question, for the name `*`, which every
    /// device answers whatever it is called.
    static func nodeStatusRequest(transaction: UInt16) -> [UInt8] {
        var packet: [UInt8] = [
            UInt8(transaction >> 8), UInt8(transaction & 0xFF),
            0, 0,
            0, 1, 0, 0, 0, 0, 0, 0,
        ]
        // A NetBIOS name is sixteen bytes, each written as two letters: `*` is "CK", every
        // zero byte after it "AA".
        packet.append(32)
        packet.append(contentsOf: Array("CK".utf8))
        packet.append(contentsOf: [UInt8](repeating: UInt8(ascii: "A"), count: 30))
        packet.append(0)
        packet.append(contentsOf: [0, UInt8(nodeStatus), 0, 1])
        return packet
    }

    /// The name of the device in the answer to a node status request with this transaction
    /// number. Nil for anything else: another transaction, a question instead of an answer, a
    /// damaged or cut off packet, a device that lists no name of its own.
    ///
    /// A device lists several names, each fifteen bytes and a kind. The one taken is its own
    /// computer name (kind `0x00`, not a group); failing that, the name it shares files under
    /// (kind `0x20`). A name with bytes outside printable ASCII is skipped: its code page is
    /// not known, so it could only be guessed at.
    static func nodeName(in response: [UInt8], transaction: UInt16) -> String? {
        guard response.count >= 12,
              UInt16(response[0]) << 8 | UInt16(response[1]) == transaction,
              // An answer, without an error code.
              response[2] & 0x80 != 0, response[3] & 0x0F == 0
        else { return nil }
        let questions = Int(response[4]) << 8 | Int(response[5])
        let answers = Int(response[6]) << 8 | Int(response[7])
        guard answers >= 1, questions <= 1 else { return nil }

        var cursor = 12
        if questions == 1 {
            guard let question = DNSWire.name(in: response, at: cursor) else { return nil }
            cursor = question.end + 4
        }
        // The answer record: name, type, class, time to live, length, then the data.
        guard let owner = DNSWire.name(in: response, at: cursor) else { return nil }
        cursor = owner.end
        guard cursor + 10 <= response.count,
              UInt16(response[cursor]) << 8 | UInt16(response[cursor + 1]) == nodeStatus
        else { return nil }
        let length = Int(response[cursor + 8]) << 8 | Int(response[cursor + 9])
        cursor += 10
        guard length >= 1, cursor + length <= response.count else { return nil }
        let end = cursor + length
        let count = Int(response[cursor])
        cursor += 1
        // Each entry: fifteen bytes of name, one for its kind, two of flags.
        guard cursor + count * 18 <= end else { return nil }

        var shared: String?
        for entry in 0..<count {
            let start = cursor + entry * 18
            let kind = response[start + 15]
            let isGroup = response[start + 16] & 0x80 != 0
            guard !isGroup, kind == 0x00 || kind == 0x20, let name = text(of: response[start..<(start + 15)]) else { continue }
            if kind == 0x00 { return name }
            shared = shared ?? name
        }
        return shared
    }

    /// A name without the spaces it is padded with. Nil when nothing is left, or when it holds
    /// a byte that is not printable ASCII.
    private static func text(of bytes: ArraySlice<UInt8>) -> String? {
        var bytes = bytes
        while let last = bytes.last, last == 0x20 || last == 0 { bytes = bytes.dropLast() }
        guard !bytes.isEmpty, bytes.allSatisfy({ (0x20...0x7E).contains($0) }) else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }
}

/// Asks over a real UDP socket that never blocks. A dispatch source reports the answer, so no
/// thread waits for it. The socket is closed as soon as the answer is in, the timeout has
/// passed or the task is cancelled.
struct NetBIOSNodeStatus: NetBIOSResolving {
    private static let queue = DispatchQueue(label: "SeineKit.netbios")

    /// The port the question goes to. Only a test asks another one.
    var port = NetBIOS.port

    func name(of address: IPv4Address, timeout: Duration) async -> String? {
        guard !Task.isCancelled, case let .success(descriptor) = Sockets.open(type: SOCK_DGRAM, protocol: IPPROTO_UDP) else {
            return nil
        }
        // Connected, so that only this device can answer on this socket.
        let transaction = UInt16.random(in: .min ... .max)
        let request = NetBIOS.nodeStatusRequest(transaction: transaction)
        let isSent = Sockets.withAddress(address, port: port) { destination, length in
            connect(descriptor, destination, length) == 0 && send(descriptor, request, request.count, 0) == request.count
        }
        guard isSent else {
            close(descriptor)
            return nil
        }

        let outcome = OneShot<String?>()
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: Self.queue)
        source.setEventHandler {
            var buffer = [UInt8](repeating: 0, count: 2048)
            let count = recv(descriptor, &buffer, buffer.count, 0)
            // A refusal ("nothing listens on that port") ends the wait at once. A datagram
            // that is not the answer is passed over; the next may be.
            if count < 0 {
                if errno != EAGAIN { outcome.fulfil(nil); source.cancel() }
                return
            }
            guard let name = NetBIOS.nodeName(in: Array(buffer.prefix(count)), transaction: transaction) else { return }
            outcome.fulfil(name)
            source.cancel()
        }
        // The only place the socket is closed, so it happens exactly once, whichever way the
        // question ends.
        source.setCancelHandler { close(descriptor) }
        source.resume()
        Self.queue.asyncAfter(deadline: .now() + timeout.dispatchInterval) {
            outcome.fulfil(nil)
            source.cancel()
        }
        return await withTaskCancellationHandler {
            await outcome.value()
        } onCancel: {
            outcome.fulfil(nil)
            source.cancel()
        }
    }
}
