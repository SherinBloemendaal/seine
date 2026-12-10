import Dispatch
import Synchronization
import dnssd

/// Asks the resolver of the system, through the DNS-SD library. The answer arrives as
/// callbacks on a dispatch queue, so no thread waits for it.
struct SystemDNSService: DNSQuerying {
    /// One serial queue for all lookups: starting a query, its callbacks, its timeout and its
    /// end all run here, one after the other.
    private static let queue = DispatchSerialQueue(label: "SeineKit.dns")

    func records(for name: String, type: UInt16, timeout: Duration) async throws(DNSError) -> [DNSRawRecord] {
        guard !Task.isCancelled else { throw .cancelled }
        let query = DNSQuery(type: type)
        Self.queue.async { query.start(name, on: Self.queue) }
        Self.queue.asyncAfter(deadline: .now() + timeout.dispatchInterval) { query.finish(.failure(.timeout)) }
        let outcome = await withTaskCancellationHandler {
            await query.outcome.value()
        } onCancel: {
            Self.queue.async { query.finish(.failure(.cancelled)) }
        }
        return try outcome.get()
    }
}

/// One running question. Everything except waiting for the outcome happens on the queue of
/// `SystemDNSService`.
private final class DNSQuery: Sendable {
    private struct State {
        /// The running query, nil before it started and after it ended.
        var reference: DNSServiceRef?
        var records: [DNSRawRecord] = []
        var isFinished = false
    }

    let outcome = OneShot<Result<[DNSRawRecord], DNSError>>()
    private let type: UInt16
    private let state = Mutex(State())

    init(type: UInt16) {
        self.type = type
    }

    /// Hands the question to the system. The answers come to `received`.
    func start(_ name: String, on queue: DispatchQueue) {
        let status = state.withLock { state -> DNSServiceErrorType? in
            guard !state.isFinished else { return nil }
            // The pointer does not keep this object alive. The caller does, until the outcome
            // is in, and the outcome is only given after the query is closed: no callback
            // comes later.
            let context = Unmanaged.passUnretained(self).toOpaque()
            // With "intermediates" the resolver also reports the aliases it follows, and says
            // so when the name or the record does not exist instead of staying silent.
            let status = DNSServiceQueryRecord(
                &state.reference, DNSServiceFlags(kDNSServiceFlagsReturnIntermediates), 0, name, type, UInt16(kDNSServiceClass_IN),
                { _, flags, _, error, name, type, _, length, data, ttl, context in
                    guard let context else { return }
                    let record: DNSRawRecord? = if let name, let data, error == kDNSServiceErr_NoError {
                        DNSRawRecord(
                            name: Hostname.cleaned(String(cString: name)) ?? ".",
                            type: type,
                            ttl: ttl,
                            data: Array(UnsafeRawBufferPointer(start: data, count: Int(length)))
                        )
                    } else {
                        nil
                    }
                    Unmanaged<DNSQuery>.fromOpaque(context).takeUnretainedValue().received(record, flags: flags, error: error)
                },
                context
            )
            if status == kDNSServiceErr_NoError, let reference = state.reference {
                DNSServiceSetDispatchQueue(reference, queue)
            }
            return status
        }
        guard let status, status != kDNSServiceErr_NoError else { return }
        finish(.failure(status == kDNSServiceErr_BadParam ? .invalidName : .failed(code: status)))
    }

    /// One callback of the query: a record, or the news that there is none.
    private func received(_ record: DNSRawRecord?, flags: DNSServiceFlags, error: DNSServiceErrorType) {
        switch Int(error) {
        case kDNSServiceErr_NoError:
            break
        case kDNSServiceErr_NoSuchRecord, kDNSServiceErr_NoSuchName:
            return finish(.failure(.notFound))
        default:
            return finish(.failure(.failed(code: error)))
        }
        let records = state.withLock { state -> [DNSRawRecord]? in
            if let record, flags & DNSServiceFlags(kDNSServiceFlagsAdd) != 0, !state.records.contains(record) {
                state.records.append(record)
            }
            // The answer is whole when the resolver has nothing more waiting and a record of
            // the type asked for is in. An alias alone is not an answer yet: the record it
            // leads to follows.
            let isWhole = flags & DNSServiceFlags(kDNSServiceFlagsMoreComing) == 0 && state.records.contains { $0.type == type }
            return isWhole ? state.records : nil
        }
        if let records { finish(.success(records)) }
    }

    /// Closes the query and gives the outcome. Only the first call counts. Runs on the queue
    /// the callbacks arrive on, so after it no callback is under way or will come.
    func finish(_ result: Result<[DNSRawRecord], DNSError>) {
        let isFirst = state.withLock { state in
            guard !state.isFinished else { return false }
            state.isFinished = true
            if let reference = state.reference { DNSServiceRefDeallocate(reference) }
            state.reference = nil
            return true
        }
        if isFirst { outcome.fulfil(result) }
    }
}
