import Dispatch
import Synchronization

/// Hands one value to one waiting task, whichever of the two arrives first.
///
/// This is the bridge between callback code (a dispatch source, a timer, a blocking call on
/// its own thread) and `await`. Several callbacks may race to answer: the first value wins and
/// later ones are dropped, so the continuation is resumed exactly once on every path.
final class OneShot<Value: Sendable>: Sendable {
    private enum State {
        case idle
        case waiting(CheckedContinuation<Value, Never>)
        case early(Value)
        case finished
    }

    private let state = Mutex<State>(.idle)

    /// Gives the value. Does nothing when a value was given before.
    func fulfil(_ value: Value) {
        let waiter = state.withLock { state -> CheckedContinuation<Value, Never>? in
            switch state {
            case .idle:
                state = .early(value)
                return nil
            case let .waiting(continuation):
                state = .finished
                return continuation
            case .early, .finished:
                return nil
            }
        }
        waiter?.resume(returning: value)
    }

    /// Waits for the value. Only one task may wait, and only once.
    func value() async -> Value {
        await withCheckedContinuation { continuation in
            let early = state.withLock { state -> Value? in
                switch state {
                case .idle:
                    state = .waiting(continuation)
                    return nil
                case let .early(value):
                    state = .finished
                    return value
                case .waiting, .finished:
                    preconditionFailure("OneShot.value() may be awaited only once")
                }
            }
            if let early { continuation.resume(returning: early) }
        }
    }
}

/// A sleep that another task can cut short.
///
/// One task sleeps until a deadline; any other may wake it before that, for example because
/// the answer the sleeper waits for has come in. A wake that arrives just before the sleep
/// starts is not lost: that sleep returns at once.
final class Snooze: Sendable {
    private struct State {
        var sleeper: Task<Void, Never>?
        var isWoken = false
    }

    private let state = Mutex(State())

    /// Returns at the deadline, when `wake` is called, or when the calling task is cancelled,
    /// whichever comes first. For one sleeper at a time.
    func sleep(until deadline: ContinuousClock.Instant) async {
        // The sleep is its own small task, because that is what a wake can cancel without
        // cancelling the caller.
        let sleeper = Task { _ = try? await Task.sleep(until: deadline, clock: .continuous) }
        let wasWoken = state.withLock { state in
            if state.isWoken {
                state.isWoken = false
                return true
            }
            state.sleeper = sleeper
            return false
        }
        if wasWoken { sleeper.cancel() }
        await withTaskCancellationHandler {
            await sleeper.value
        } onCancel: {
            sleeper.cancel()
        }
        state.withLock { $0.sleeper = nil }
    }

    /// Ends the sleep that is under way, or else the next one.
    func wake() {
        state.withLock { state in
            if let sleeper = state.sleeper {
                sleeper.cancel()
            } else {
                state.isWoken = true
            }
        }
    }
}

/// Where calls that can block a thread run, so that they never occupy one of the few threads
/// Swift concurrency has.
enum BlockingWork {
    /// For short system calls and file reads.
    static let queue = DispatchQueue(label: "SeineKit.blocking", attributes: .concurrent)
    /// For the timeouts of blocking calls. Separate, so a timeout still fires on time when every
    /// thread of the work queue is stuck in a call.
    static let timers = DispatchQueue(label: "SeineKit.blocking.timers")
}

/// Runs one blocking call on a dispatch queue and waits for it without blocking the caller.
///
/// Returns nil when the timeout passes first or the waiting task is cancelled. A blocking call
/// cannot be interrupted, so in both cases it keeps its thread until it returns by itself; its
/// result is then thrown away.
func runBlocking<Value: Sendable>(
    on queue: DispatchQueue,
    timeout: Duration? = nil,
    _ work: @escaping @Sendable () -> Value
) async -> Value? {
    let result = OneShot<Value?>()
    queue.async { result.fulfil(work()) }
    if let timeout {
        BlockingWork.timers.asyncAfter(deadline: .now() + timeout.dispatchInterval) { result.fulfil(nil) }
    }
    return await withTaskCancellationHandler {
        await result.value()
    } onCancel: {
        result.fulfil(nil)
    }
}

extension Duration {
    /// The same length of time for a dispatch deadline, to the nanosecond.
    var dispatchInterval: DispatchTimeInterval {
        let parts = components
        let (whole, overflow) = parts.seconds.multipliedReportingOverflow(by: 1_000_000_000)
        guard !overflow, let nanoseconds = Int(exactly: whole + parts.attoseconds / 1_000_000_000) else { return .never }
        return .nanoseconds(max(0, nanoseconds))
    }
}

/// Runs `work` for every element that arrives, with at most `limit` running at the same time.
/// Returns when the stream has ended and all work is done. On cancellation it stops taking
/// elements, and the work that runs is cancelled with it.
func forEachConcurrently<Element: Sendable>(
    _ elements: AsyncStream<Element>,
    limit: Int,
    _ work: @escaping @Sendable (Element) async -> Void
) async {
    await withTaskGroup(of: Void.self) { group in
        var running = 0
        for await element in elements {
            if running >= max(1, limit) {
                await group.next()
                running -= 1
            }
            group.addTask { await work(element) }
            running += 1
        }
    }
}

/// The same for a list that is known up front.
func forEachConcurrently<Element: Sendable>(
    _ elements: [Element],
    limit: Int,
    _ work: @escaping @Sendable (Element) async -> Void
) async {
    await withTaskGroup(of: Void.self) { group in
        var running = 0
        for element in elements {
            if Task.isCancelled { break }
            if running >= max(1, limit) {
                await group.next()
                running -= 1
            }
            group.addTask { await work(element) }
            running += 1
        }
    }
}
