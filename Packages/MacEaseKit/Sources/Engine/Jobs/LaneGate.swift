import Foundation

/// Async semaphore; cancellation releases waiters.
actor LaneGate {
    private struct Waiter {
        let id: UInt64
        let continuation: CheckedContinuation<Void, any Error>
    }

    private var width: Int
    private var inUse = 0
    private var nextID: UInt64 = 0
    private var waiters: [Waiter] = []
    private var head = 0

    init(width: Int) {
        self.width = max(1, width)
    }

    func acquire() async throws {
        try Task.checkCancellation()
        if inUse < width {
            inUse += 1
            return
        }
        nextID &+= 1
        let id = nextID
        try await withTaskCancellationHandler {
            try await waitForSlot(id)
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    private func waitForSlot(_ id: UInt64) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            if Task.isCancelled {
                continuation.resume(throwing: CancellationError())
            } else {
                waiters.append(Waiter(id: id, continuation: continuation))
            }
        }
    }

    func release() {
        inUse -= 1
        wakeWaiters()
    }

    func setWidth(_ newWidth: Int) {
        width = max(1, newWidth)
        wakeWaiters()
    }

    private func wakeWaiters() {
        while inUse < width, head < waiters.count {
            inUse += 1
            let waiter = waiters[head]
            head += 1
            waiter.continuation.resume()
        }
        if head >= waiters.count {
            waiters.removeAll(keepingCapacity: true)
            head = 0
        } else if head >= 64, head * 2 >= waiters.count {
            waiters.removeFirst(head)
            head = 0
        }
    }

    private func cancelWaiter(_ id: UInt64) {
        guard head < waiters.count else { return }
        for index in head..<waiters.count where waiters[index].id == id {
            let waiter = waiters.remove(at: index)
            waiter.continuation.resume(throwing: CancellationError())
            return
        }
    }
}
