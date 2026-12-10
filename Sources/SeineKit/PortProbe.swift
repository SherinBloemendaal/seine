import Darwin
import Dispatch

/// Finds out whether a TCP port accepts connections. A protocol so tests need no network.
protocol PortProbing: Sendable {
    /// True when the connection was accepted within the timeout. A refusal, silence and a
    /// cancelled task all give false.
    func isOpen(_ address: IPv4Address, port: UInt16, timeout: Duration) async -> Bool
}

/// Probes with a plain TCP connect on a socket that never blocks. A dispatch source reports
/// when the connect has succeeded or failed, so no thread waits for it. Nothing is sent over
/// the connection; it is closed as soon as the answer is known.
struct SocketPortProber: PortProbing {
    private static let queue = DispatchQueue(label: "SeineKit.ports")

    func isOpen(_ address: IPv4Address, port: UInt16, timeout: Duration) async -> Bool {
        guard !Task.isCancelled, case let .success(descriptor) = Sockets.open(type: SOCK_STREAM, protocol: IPPROTO_TCP) else {
            return false
        }
        let (status, code) = Sockets.withAddress(address, port: port) { destination, length in
            let status = connect(descriptor, destination, length)
            return (status, errno)
        }
        // Connected at once, which happens for a port on this Mac itself.
        guard status != 0 else {
            close(descriptor)
            return true
        }
        guard code == EINPROGRESS else {
            close(descriptor)
            return false
        }

        let outcome = OneShot<Bool>()
        let source = DispatchSource.makeWriteSource(fileDescriptor: descriptor, queue: Self.queue)
        // The socket becomes writable when the connect is over, either way. The socket's error
        // then tells which: zero means connected.
        source.setEventHandler {
            var error: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            let read = getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &error, &length)
            outcome.fulfil(read == 0 && error == 0)
            source.cancel()
        }
        // The only place the socket is closed, so it happens exactly once, whichever of the
        // three ways the probe ends: answer, timeout or cancellation.
        source.setCancelHandler { close(descriptor) }
        source.resume()
        Self.queue.asyncAfter(deadline: .now() + timeout.dispatchInterval) {
            outcome.fulfil(false)
            source.cancel()
        }
        return await withTaskCancellationHandler {
            await outcome.value()
        } onCancel: {
            outcome.fulfil(false)
            source.cancel()
        }
    }
}
