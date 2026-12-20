import Foundation

/// Wzajemne wykluczanie dla kodu asynchronicznego: kolejne `run` wykonują się po kolei, także gdy któreś czeka na `await`
/// (actor i `@MainActor` są reentrantne na `await`, więc same nie szeregują zapisów). Kolejność oczekujących jest zachowana.
public final class AsyncMutex: @unchecked Sendable {
    private let lock = NSLock()
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init() {}

    public func acquire() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumeNow = lock.withLock { () -> Bool in
                if busy {
                    waiters.append(continuation)
                    return false
                }
                busy = true
                return true
            }
            if resumeNow { continuation.resume() }
        }
    }

    public func release() {
        let next = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            if waiters.isEmpty {
                busy = false
                return nil
            }
            return waiters.removeFirst()
        }
        next?.resume()
    }

    /// Wykonuje się w izolacji wołającego (np. `@MainActor`), więc domknięcie nie przekracza granicy aktora.
    public func run<T>(isolation: isolated (any Actor)? = #isolation, _ work: () async throws -> T) async rethrows -> T {
        await acquire()
        defer { release() }
        return try await work()
    }
}
