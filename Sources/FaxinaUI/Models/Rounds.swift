import Foundation

/// The little that runs once a minute while Faxina is open, even with every window closed.
@MainActor
final class Rounds {
    var work: () async -> Void = {}
    var interval = Duration.seconds(60)
    private var task: Task<Void, Never>?

    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled, let self {
                await work()
                // The exact moment does not matter: the Mac may join it with other work.
                try? await Task.sleep(for: interval, tolerance: interval / 6)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }
}
