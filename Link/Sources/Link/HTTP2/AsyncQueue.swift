import Foundation

/// A multi-producer queue with one async consumer at a time. A consumer whose task is cancelled
/// stops waiting with `CancellationError` and leaves the queue usable, which `AsyncStream` does not.
public final class AsyncQueue<Element>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Element] = []
    private var finished: Error?
    private var isFinished = false
    private var waiter: (id: UInt64, continuation: CheckedContinuation<Element, Error>)?
    private var nextWaiterID: UInt64 = 0

    public init() {}

    public func push(_ item: Element) {
        lock.lock()
        if let waiter {
            self.waiter = nil
            lock.unlock()
            waiter.continuation.resume(returning: item)
        } else {
            items.append(item)
            lock.unlock()
        }
    }

    /// Ends the queue. Items already queued are still delivered; after them `next()` throws `error`.
    public func finish(_ error: Error) {
        lock.lock()
        guard !isFinished else { lock.unlock(); return }
        isFinished = true
        finished = error
        let waiter = self.waiter
        self.waiter = nil
        lock.unlock()
        waiter?.continuation.resume(throwing: error)
    }

    public func next() async throws -> Element {
        let id: UInt64 = lock.withLock {
            nextWaiterID += 1
            return nextWaiterID
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                if !items.isEmpty {
                    let item = items.removeFirst()
                    lock.unlock()
                    continuation.resume(returning: item)
                } else if isFinished {
                    lock.unlock()
                    continuation.resume(throwing: finished ?? StreamError.closed)
                } else if Task.isCancelled {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiter = (id, continuation)
                    lock.unlock()
                }
            }
        } onCancel: {
            lock.lock()
            if let waiter, waiter.id == id {
                self.waiter = nil
                lock.unlock()
                waiter.continuation.resume(throwing: CancellationError())
            } else {
                lock.unlock()
            }
        }
    }
}
