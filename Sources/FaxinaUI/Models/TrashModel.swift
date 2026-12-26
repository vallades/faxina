import FaxinaCore
import Foundation
import Observation

/// How much each Trash holds. There is nothing here to empty them with.
@MainActor @Observable
public final class TrashModel {
    enum Phase: Equatable {
        case idle
        case scanning
        case results([TrashSummary], Date)
    }

    private(set) var phase: Phase = .idle
    /// The app removed something after the search began, and it may have gone to a Trash.
    private(set) var isOutdated = false
    public var errorMessage: String?
    @ObservationIgnored var onMeasured: ([TrashSummary], _ start: Date) -> Void = { _, _ in }

    private let environment: AppEnvironment
    private var generation = 0
    private var stop: (() -> Void)?

    init(environment: AppEnvironment) {
        self.environment = environment
    }

    public func scan() async { await scan(withDisks: true) }

    /// Without the other disks, none is woken up and macOS has nothing to ask about them.
    func scan(withDisks: Bool) async {
        stop?()
        generation += 1
        let run = generation
        let start = Date()
        phase = .scanning
        isOutdated = false
        errorMessage = nil
        do {
            let config = try environment.scanConfig()
            let environment = environment
            // Asking for the disks may wait for one that does not answer.
            let task = Task.detached {
                try TrashScanner(config: config, home: environment.home, volumes: withDisks ? environment.volumes() : []).scan()
            }
            stop = { task.cancel() }
            let found = try await task.value
            guard run == generation else { return }
            phase = .results(found, Date())
            onMeasured(found, start)
        } catch {
            guard run == generation else { return }
            phase = .idle
            errorMessage = message(for: error)
        }
    }

    func noteRemoval() { isOutdated = true }

    /// Forgets the results, or gives up waiting for them.
    public func reset() {
        stop?()
        generation += 1
        phase = .idle
        errorMessage = nil
    }
}
