import FaxinaCore
import Foundation
import Observation

/// The cleaning flow: scan, choose, check again, confirm, clean.
///
/// It has no way of its own to remove anything. The choice narrows the plan,
/// `Applier.review` checks it again, and only that review can be applied.
@MainActor @Observable
public final class CleanupModel {
    public enum Phase: Equatable {
        case idle
        case scanning
        case results(Plan)
        /// The chosen folders are being checked again, before asking.
        case checking(Plan)
        case confirming(Plan, Review)
        case cleaning(Plan, Review)
        /// `stoppedEarly`: the engine gave up, so some confirmed folders have no result.
        case done(Plan, Review, [ApplyResult], stoppedEarly: Bool)
    }

    public private(set) var phase: Phase = .idle
    /// Paths of the chosen folders.
    public private(set) var selection: Set<String> = []
    /// What came chosen from the search.
    private var suggested: Set<String> = []
    /// What is chosen is not what came chosen.
    var isEdited: Bool { selection != suggested }
    /// The last thing the engine said it was doing, in Portuguese.
    public private(set) var progress = ""
    public var errorMessage: String?

    /// Something else is being removed: only one screen acts at a time.
    var isBlocked: () -> Bool = { false }
    var onCleaned: () -> Void = {}

    private let environment: AppEnvironment
    private var applier: Applier?
    /// The search that is running, or the last one.
    private(set) var search: Task<Plan, any Error>?
    /// Changes whenever what is running stops mattering.
    private var generation = 0

    public init(environment: AppEnvironment = .live) {
        self.environment = environment
    }

    /// While true, quitting would cut a removal in half.
    public var isCleaning: Bool {
        if case .cleaning = phase { true } else { false }
    }

    public var plan: Plan? {
        switch phase {
        case .idle, .scanning: nil
        case .results(let plan), .checking(let plan), .confirming(let plan, _), .cleaning(let plan, _), .done(let plan, _, _, _):
            plan
        }
    }

    // MARK: - Scan

    public func scan() async { await scan(keepsPlan: true) }

    func scan(keepsPlan: Bool) async {
        guard !isCleaning else { return }
        search?.cancel()
        let run = start(.scanning)
        do {
            let config = try environment.scanConfig()
            try ConfigStore.validate(config)
            let report = reporter(run)
            let task = Task.detached { try await DependencyScanner(config: config).scan(progress: report) }
            search = task
            let plan = try await task.value
            guard run == generation else { return }
            suggested = Set(plan.candidates.filter { Self.action(for: $0) == .delete }.map(\.path))
            selection = suggested
            phase = .results(plan)
            guard keepsPlan else { return }
            // As the command line does, so that `faxina show` can read it.
            do {
                try environment.plans.save(plan)
            } catch {
                errorMessage = message(for: error)
            }
        } catch {
            guard run == generation else { return }
            phase = .idle
            errorMessage = message(for: error)
        }
    }

    // MARK: - Choice

    /// What would be done with it: only certain things are deleted for good.
    public nonisolated static func action(for candidate: Candidate) -> ActionKind {
        Applier.action(planned: candidate, current: candidate) ?? candidate.action
    }

    public func isSelected(_ candidate: Candidate) -> Bool {
        selection.contains(candidate.path)
    }

    public func set(_ candidates: [Candidate], selected: Bool) {
        guard case .results = phase else { return }
        if selected {
            selection.formUnion(candidates.map(\.path))
        } else {
            selection.subtract(candidates.map(\.path))
        }
    }

    public var selectedCandidates: [Candidate] {
        plan?.candidates.filter(isSelected) ?? []
    }

    /// An upper bound, as every size shown.
    public var selectedSize: Int64 {
        selectedCandidates.reduce(0) { $0 + $1.realSize }
    }

    // MARK: - Check, confirm, clean

    public func review() async {
        guard case .results(let plan) = phase, !selectedCandidates.isEmpty else { return }
        guard !isBlocked() else {
            errorMessage = FileMoveModel.blockedMessage
            return
        }
        var chosen = plan
        chosen.candidates = selectedCandidates
        let run = start(.checking(plan))
        do {
            let config = try environment.applyConfig()
            try ConfigStore.validate(config)
            let applier = Applier(config: config, history: environment.history, remover: Remover(trash: environment.trash))
            let review = try await applier.review(chosen, progress: reporter(run))
            guard run == generation else { return }
            self.applier = applier
            phase = .confirming(plan, review)
        } catch {
            guard run == generation else { return }
            phase = .results(plan)
            errorMessage = message(for: error)
        }
    }

    /// The only path to `Applier.apply`: from the confirmation on screen.
    public func confirm() async {
        guard case .confirming(let plan, let review) = phase, !review.items.isEmpty, let applier else { return }
        guard !isBlocked() else {
            cancel()
            errorMessage = FileMoveModel.blockedMessage
            return
        }
        // The question may have been on screen for a long time, and a folder
        // protected meanwhile must count: ask again if anything changed.
        do {
            guard try environment.applyConfig() == applier.config else {
                cancel()
                errorMessage = "A configuração mudou desde a conferência. Nada foi removido: confira de novo."
                return
            }
        } catch {
            cancel()
            errorMessage = message(for: error)
            return
        }
        let run = start(.cleaning(plan, review))
        self.applier = nil
        do {
            let results = try await applier.apply(review, progress: reporter(run))
            phase = .done(plan, review, results, stoppedEarly: false)
            if results.contains(where: \.outcome.didRemove) { onCleaned() }
        } catch ApplyError.historyUnavailable(let detail, let done) {
            errorMessage = message(for: ApplyError.historyUnavailable(detail, done: done))
            phase = .done(plan, review, done, stoppedEarly: true)
            // The one it stopped at may have gone without a result.
            onCleaned()
        } catch {
            errorMessage = message(for: error)
            phase = .results(plan)
        }
    }

    /// Chosen folders with no result: refused at the second check, or never
    /// reached because the engine stopped. Results come in the order of the items.
    static func kept(_ review: Review, _ results: [ApplyResult]) -> [(path: String, reason: String)] {
        review.refused.map { ($0.path, $0.reason) }
            + review.items.dropFirst(results.count).map {
                ($0.candidate.path, "Não processada: a limpeza parou antes.")
            }
    }

    /// Every confirmed folder went, and none was refused.
    static func isClean(_ review: Review, _ results: [ApplyResult], stoppedEarly: Bool) -> Bool {
        !stoppedEarly && !results.isEmpty && kept(review, results).isEmpty && results.allSatisfy(\.outcome.isDone)
    }

    /// Gives up what has not acted yet. Removing cannot be interrupted here.
    public func cancel() {
        switch phase {
        case .scanning:
            search?.cancel()
            _ = start(.idle)
        case .checking(let plan), .confirming(let plan, _):
            _ = start(.results(plan))
        case .idle, .results, .cleaning, .done:
            break
        }
        applier = nil
    }

    /// Forgets the results, after the configuration changed.
    public func reset() {
        guard !isCleaning else { return }
        search?.cancel()
        _ = start(.idle)
        applier = nil
        selection = []
        suggested = []
    }

    private func start(_ next: Phase) -> Int {
        generation += 1
        phase = next
        progress = ""
        errorMessage = nil
        return generation
    }

    private func reporter(_ run: Int) -> @Sendable (String) -> Void {
        { [weak self] text in
            Task { @MainActor in
                guard let self, run == self.generation else { return }
                self.progress = DisplayText.printable(text)
            }
        }
    }
}

extension ApplyResult.Outcome {
    /// It left its place whole.
    var isDone: Bool {
        switch self {
        case .deleted, .trashed: true
        case .partial, .refused, .failed: false
        }
    }

    /// Some of it left its place.
    var didRemove: Bool {
        switch self {
        case .deleted, .trashed, .partial: true
        case .refused, .failed: false
        }
    }
}
