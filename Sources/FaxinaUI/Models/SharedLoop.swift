/// Work that runs while at least one screen wants it. Several wanting it are still one.
@MainActor final class SharedLoop {
    private var watchers = 0
    private var task: Task<Void, Never>?

    /// Returns when the task that called it is cancelled.
    func join(_ work: @escaping @MainActor () async -> Void) async {
        enter(work)
        await Self.untilCancelled()
        leave()
    }

    static func untilCancelled() async {
        while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
    }

    /// For who wants more than one. Each one needs its `leave`.
    func enter(_ work: @escaping @MainActor () async -> Void) {
        watchers += 1
        if task == nil { task = Task { await work() } }
    }

    func leave() {
        watchers -= 1
        guard watchers == 0 else { return }
        task?.cancel()
        task = nil
    }
}
