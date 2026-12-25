import Foundation

/// Blocking fan-out over GCD. Results keep the order of `items`.
/// Never call it from the Swift cooperative pool.
func parallelMap<Item: Sendable, Output: Sendable>(
    _ items: [Item], _ transform: @Sendable (Item) -> Output
) -> [Output] {
    let results = ResultSlots<Output>(count: items.count)
    DispatchQueue.concurrentPerform(iterations: items.count) { index in
        results.set(transform(items[index]), at: index)
    }
    return results.values()
}

private final class ResultSlots<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var slots: [Value?]

    init(count: Int) {
        slots = Array(repeating: nil, count: count)
    }

    func set(_ value: Value, at index: Int) {
        lock.withLock { slots[index] = value }
    }

    func values() -> [Value] {
        lock.withLock { slots.compactMap { $0 } }
    }
}

/// Delivers progress messages one at a time, whatever thread reports them.
final class ProgressReporter: @unchecked Sendable {
    private let lock = NSLock()
    private let callback: (@Sendable (String) -> Void)?
    private var counter = 0
    /// Apart from `lock`, held while a message is delivered: cancelling never waits for that.
    private let cancelLock = NSLock()
    private var cancelled = false

    init(_ callback: (@Sendable (String) -> Void)?) {
        self.callback = callback
    }

    func report(_ message: String) {
        lock.withLock { callback?(message) }
    }

    /// Reports `message` with a running count, in the order the items finish.
    func step(total: Int, _ message: (Int, Int) -> String) {
        lock.withLock {
            counter += 1
            callback?(message(counter, total))
        }
    }

    /// Who asked no longer wants the answer.
    var isCancelled: Bool { cancelLock.withLock { cancelled } }

    func cancel() { cancelLock.withLock { cancelled = true } }

    func resetSteps() {
        lock.withLock { counter = 0 }
    }
}
