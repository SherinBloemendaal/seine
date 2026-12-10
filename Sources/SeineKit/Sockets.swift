import Darwin

/// The few socket calls the scan needs, wrapped so the pointer work is in one place.
enum Sockets {
    /// Calls `body` with `address` and `port` as the socket address the C calls expect.
    static func withAddress<Result>(
        _ address: IPv4Address,
        port: UInt16,
        _ body: (UnsafePointer<sockaddr>, socklen_t) -> Result
    ) -> Result {
        var storage = sockaddr_in()
        storage.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        storage.sin_family = sa_family_t(AF_INET)
        storage.sin_port = port.bigEndian
        storage.sin_addr = in_addr(s_addr: address.rawValue.bigEndian)
        return withUnsafePointer(to: &storage) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
    }

    /// Makes every call on the socket return at once instead of waiting. False when the socket
    /// refuses, in which case it must not be used: a call on it could block a thread.
    static func makeNonBlocking(_ descriptor: Int32) -> Bool {
        let flags = fcntl(descriptor, F_GETFL)
        return flags >= 0 && fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0
    }

    /// A new IPv4 socket that never blocks, or the reason it could not be made.
    static func open(type: Int32, protocol number: Int32) -> Result<Int32, SocketError> {
        let descriptor = socket(AF_INET, type, number)
        guard descriptor >= 0 else { return .failure(SocketError(code: errno)) }
        guard makeNonBlocking(descriptor) else {
            let code = errno
            close(descriptor)
            return .failure(SocketError(code: code))
        }
        return .success(descriptor)
    }

    /// The bytes of a socket address the kernel handed out, cut to the length it states.
    static func bytes(of address: UnsafePointer<sockaddr>) -> [UInt8] {
        let length = Int(address.pointee.sa_len)
        return Array(UnsafeRawBufferPointer(start: UnsafeRawPointer(address), count: length))
    }
}

/// A socket could not be made. `code` is the `errno` value, for example `EPERM` in a sandbox
/// that forbids networking.
struct SocketError: Error, Equatable, Sendable {
    let code: Int32
}
