import Darwin
import Dispatch
import Synchronization

/// How a DNS question travels: in one datagram, or over a connection when the answer is too
/// large for one.
enum DNSChannel: Hashable, Sendable {
    /// UDP: one datagram there, one back.
    case datagram
    /// TCP: every message with its length in two bytes in front.
    case stream
}

/// Carries one DNS message to a server and brings the answer back. A protocol so tests need
/// no network.
protocol DNSTransport: Sendable {
    /// Sends `query` and gives the first message that comes back and that `accepting` says is
    /// the answer. Over a datagram channel anything else is passed over and the wait goes on;
    /// over a stream it ends the exchange. Throws `timeout` when no answer came in time,
    /// `cancelled` when the task was cancelled, and `failed` with `DNSError.socketFailure`
    /// when the system refuses the socket or the server refuses the connection.
    func exchange(
        _ query: [UInt8],
        with server: IPv4Address,
        port: UInt16,
        over channel: DNSChannel,
        timeout: Duration,
        accepting: @escaping @Sendable ([UInt8]) -> Bool
    ) async throws(DNSError) -> [UInt8]
}

extension DNSError {
    /// The error for a socket call that failed with this `errno` value while asking a chosen
    /// server: `failed` with 1000 plus the value, which keeps it apart from the response codes
    /// of a server (1 to 23) and the codes of the system resolver (negative).
    static func socketFailure(_ code: Int32) -> DNSError {
        .failed(code: 1000 + code)
    }
}

/// The real thing: sockets that never block, read and written from dispatch sources, so no
/// thread waits for the server.
struct SocketDNSTransport: DNSTransport {
    private static let queue = DispatchQueue(label: "SeineKit.dns.transport")

    func exchange(
        _ query: [UInt8],
        with server: IPv4Address,
        port: UInt16,
        over channel: DNSChannel,
        timeout: Duration,
        accepting: @escaping @Sendable ([UInt8]) -> Bool
    ) async throws(DNSError) -> [UInt8] {
        guard !Task.isCancelled else { throw .cancelled }
        let exchange = DNSExchange(query: query, channel: channel, accepting: accepting)
        Self.queue.async { exchange.start(server: server, port: port, on: Self.queue) }
        Self.queue.asyncAfter(deadline: .now() + timeout.dispatchInterval) { exchange.finish(.failure(.timeout)) }
        let outcome = await withTaskCancellationHandler {
            await exchange.outcome.value()
        } onCancel: {
            Self.queue.async { exchange.finish(.failure(.cancelled)) }
        }
        return try outcome.get()
    }
}

/// One question on its way to a server and back. Everything except waiting for the outcome
/// happens on the queue of `SocketDNSTransport`.
private final class DNSExchange: Sendable {
    private struct State {
        var reader: (any DispatchSourceRead)?
        var writer: (any DispatchSourceWrite)?
        /// What still has to be written to a stream.
        var unsent: [UInt8] = []
        /// What a stream has delivered so far.
        var received: [UInt8] = []
        var isConnected = false
        var isFinished = false
    }

    let outcome = OneShot<Result<[UInt8], DNSError>>()
    private let query: [UInt8]
    private let channel: DNSChannel
    private let accepting: @Sendable ([UInt8]) -> Bool
    private let state = Mutex(State())
    /// The dispatch sources that still hold the socket. It is closed when the last lets go.
    private let holders = Mutex(0)

    init(query: [UInt8], channel: DNSChannel, accepting: @escaping @Sendable ([UInt8]) -> Bool) {
        self.query = query
        self.channel = channel
        self.accepting = accepting
    }

    /// Opens the socket, starts the connection and, for a datagram, sends the question.
    func start(server: IPv4Address, port: UInt16, on queue: DispatchQueue) {
        guard !state.withLock({ $0.isFinished }) else { return }
        let descriptor: Int32
        switch Sockets.open(type: channel == .datagram ? SOCK_DGRAM : SOCK_STREAM, protocol: channel == .datagram ? IPPROTO_UDP : IPPROTO_TCP) {
        case let .success(opened): descriptor = opened
        case let .failure(error): return finish(.failure(.socketFailure(error.code)))
        }
        // Connected also for a datagram: the socket then only hears the server that was asked.
        let (status, code) = Sockets.withAddress(server, port: port) { destination, length in
            let status = connect(descriptor, destination, length)
            return (status, errno)
        }
        guard status == 0 || code == EINPROGRESS else {
            close(descriptor)
            return finish(.failure(.socketFailure(code)))
        }
        if channel == .datagram {
            guard send(descriptor, query, query.count, 0) == query.count else {
                let code = errno
                close(descriptor)
                return finish(.failure(.socketFailure(code)))
            }
        }

        let reader = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        reader.setEventHandler { self.read(descriptor) }
        reader.setCancelHandler { self.release(descriptor) }
        holders.withLock { $0 += 1 }
        state.withLock { $0.reader = reader }
        reader.resume()
        guard channel == .stream else { return }

        // A stream becomes writable when the connection is made, or has failed.
        let writer = DispatchSource.makeWriteSource(fileDescriptor: descriptor, queue: queue)
        writer.setEventHandler { self.write(descriptor) }
        writer.setCancelHandler { self.release(descriptor) }
        holders.withLock { $0 += 1 }
        state.withLock { state in
            state.writer = writer
            state.unsent = [UInt8(query.count >> 8), UInt8(query.count & 0xFF)] + query
        }
        writer.resume()
    }

    /// One source has let go of the socket. The last one closes it, so that happens exactly
    /// once and never while a source could still use it.
    private func release(_ descriptor: Int32) {
        let isLast = holders.withLock { holders in
            holders -= 1
            return holders == 0
        }
        if isLast { close(descriptor) }
    }

    /// The stream can take data: checks that the connection was made, then writes what is
    /// left of the question.
    private func write(_ descriptor: Int32) {
        let wasConnected = state.withLock { state in
            defer { state.isConnected = true }
            return state.isConnected
        }
        if !wasConnected {
            var error: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &error, &length) == 0, error == 0 else {
                return finish(.failure(.socketFailure(error == 0 ? errno : error)))
            }
        }
        let unsent = state.withLock { $0.unsent }
        let written = send(descriptor, unsent, unsent.count, 0)
        guard written >= 0 else {
            if errno != EAGAIN { finish(.failure(.socketFailure(errno))) }
            return
        }
        state.withLock { state in
            state.unsent.removeFirst(min(written, state.unsent.count))
            guard state.unsent.isEmpty else { return }
            // All of it is on its way: nothing more to write. Cancelling only asks; the
            // source lets go of the socket later, on the queue.
            state.writer?.cancel()
            state.writer = nil
        }
    }

    /// The socket has data: takes everything that is waiting.
    private func read(_ descriptor: Int32) {
        var buffer = [UInt8](repeating: 0, count: 65_535)
        while !state.withLock({ $0.isFinished }) {
            let count = recv(descriptor, &buffer, buffer.count, 0)
            guard count >= 0 else {
                // Nothing left for now; anything else (such as "connection refused") is the end.
                if errno != EAGAIN { finish(.failure(.socketFailure(errno))) }
                return
            }
            let chunk = Array(buffer.prefix(count))
            switch channel {
            case .datagram:
                if accepting(chunk) { return finish(.success(chunk)) }
            case .stream:
                // The server closed the connection before the whole answer was in.
                guard count > 0 else { return finish(.failure(.socketFailure(ECONNRESET))) }
                let message = state.withLock { state -> [UInt8]? in
                    state.received += chunk
                    guard state.received.count >= 2 else { return nil }
                    let length = Int(state.received[0]) << 8 | Int(state.received[1])
                    guard state.received.count >= 2 + length else { return nil }
                    return Array(state.received[2..<(2 + length)])
                }
                if let message {
                    return finish(accepting(message) ? .success(message) : .failure(.socketFailure(EBADMSG)))
                }
            }
        }
    }

    /// Ends the exchange and gives the outcome. Only the first call counts.
    func finish(_ result: Result<[UInt8], DNSError>) {
        let isFirst = state.withLock { state in
            guard !state.isFinished else { return false }
            state.isFinished = true
            state.reader?.cancel()
            state.writer?.cancel()
            state.reader = nil
            state.writer = nil
            return true
        }
        if isFirst { outcome.fulfil(result) }
    }
}
