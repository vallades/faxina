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
    public var errorMessage: String?

    private let environment: AppEnvironment
    private var generation = 0

    init(environment: AppEnvironment) {
        self.environment = environment
    }

    public func scan() async {
        generation += 1
        let run = generation
        phase = .scanning
        errorMessage = nil
        do {
            let scanner = TrashScanner(
                config: try environment.scanConfig(), home: environment.home, volumes: environment.volumes())
            let found = await Task.detached { scanner.scan() }.value
            guard run == generation else { return }
            phase = .results(found, Date())
        } catch {
            phase = .idle
            errorMessage = message(for: error)
        }
    }

    /// Forgets the results, or gives up waiting for them.
    public func reset() {
        generation += 1
        phase = .idle
        errorMessage = nil
    }
}
