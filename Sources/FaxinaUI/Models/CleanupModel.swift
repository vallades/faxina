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
    /// The plan that an assistant put together, waiting to be reviewed.
    public private(set) var suggestion: Suggestion?
    /// What is chosen came from it, and not from the search alone.
    public private(set) var followed: Followed?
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

    /// Whether what is found is on screen: another search may have taken its place.
    @discardableResult
    func scan(keepsPlan: Bool) async -> Bool {
        guard !isCleaning else { return false }
        search?.cancel()
        let run = start(.scanning)
        followed = nil
        do {
            let config = try environment.scanConfig()
            try ConfigStore.validate(config)
            let report = reporter(run)
            let task = Task.detached { try await DependencyScanner(config: config).scan(progress: report) }
            search = task
            let plan = try await task.value
            guard run == generation else { return false }
            suggested = Set(plan.candidates.filter { Self.action(for: $0) == .delete }.map(\.path))
            selection = suggested
            phase = .results(plan)
            guard keepsPlan else { return true }
            // As the command line does, so that `faxina show` can read it.
            do {
                try environment.plans.save(plan)
                environment.plans.removeOld(waiting: environment.suggestions)
            } catch {
                errorMessage = message(for: error)
            }
            return true
        } catch {
            guard run == generation else { return false }
            phase = .idle
            errorMessage = message(for: error)
            return false
        }
    }

    // MARK: - What an assistant suggests

    /// What is told of the plan before a new search: nothing written by the assistant.
    public struct Suggestion: Equatable, Sendable {
        let id: String
        let count: Int
        let size: Int64
    }

    public struct Followed: Equatable, Sendable {
        let id: String
        let marked: Int
        /// In the plan, but not found again as they were.
        let gone: Int
    }

    /// Read again only when the file changes: this is asked every few seconds.
    private struct Known: Sendable {
        var id: String
        var changed: timespec
        var plan: Plan
    }
    private var known: Known?
    private var dismissals = 0

    func readSuggestion() async {
        let environment = environment
        let last = known
        let before = dismissals
        let (found, suggestion) = await Task.detached { () -> (Known?, Suggestion?) in
            guard let found = Self.suggested(environment, last) else { return (nil, nil) }
            // Not worth telling once nothing is left.
            let left = found.plan.candidates.filter { item in
                var info = stat()
                return lstat(item.path, &info) == 0
            }
            guard !left.isEmpty else { return (found, nil) }
            return (found, Suggestion(id: found.id, count: left.count, size: left.map(\.realSize).cappedSum))
        }.value
        known = found
        // Dismissed while this was being read.
        guard before == dismissals else { return }
        if suggestion != self.suggestion { self.suggestion = suggestion }
    }

    /// `nil` when assistants are off.
    private nonisolated static func suggested(_ environment: AppEnvironment, _ known: Known?) -> Known? {
        guard (try? environment.assistants.isEnabled()) == true, let id = (try? environment.suggestions.current()) ?? nil
        else { return nil }
        var info = stat()
        _ = lstat(environment.plans.directory.appendingPathComponent(id + ".json").path, &info)
        let changed = info.st_ctimespec
        if let known, known.id == id, known.changed.tv_sec == changed.tv_sec, known.changed.tv_nsec == changed.tv_nsec {
            return known
        }
        guard var plan = try? environment.plans.load(id: id), plan.origin == Plan.assistantOrigin else { return nil }
        var seen = Set<String>()
        plan.candidates.removeAll { !seen.insert($0.path).inserted }
        return Known(id: id, changed: changed, plan: plan)
    }

    /// Searches again, and only then chooses what is both in the plan and found now: the plan
    /// is a file, and never adds anything to the list.
    public func followSuggestion() async {
        guard !isCleaning, let suggestion else { return }
        let environment = environment
        let before = generation
        let plan = await Task.detached { Self.suggested(environment, nil)?.plan }.value
        // Something else began meanwhile.
        guard generation == before else { return }
        guard let plan, plan.id == suggestion.id else { return await readSuggestion() }
        // The choice only changes along with the list it is about.
        guard await scan(keepsPlan: true), case .results(let found) = phase else { return }
        let planned = Dictionary(plan.candidates.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let marked = found.candidates.filter {
            planned[$0.path]?.ruleID == $0.ruleID && planned[$0.path]?.identity == $0.identity
        }
        selection = Set(marked.map(\.path))
        followed = Followed(id: plan.id, marked: marked.count, gone: plan.candidates.count - marked.count)
    }

    public func dismissSuggestion() {
        guard let suggestion else { return }
        do {
            try environment.suggestions.dismiss(suggestion.id)
            dismissals += 1
            self.suggestion = nil
        } catch {
            errorMessage = message(for: error)
        }
    }

    // MARK: - Choice

    /// What would be done with it: only certain things are deleted for good.
    public nonisolated static func action(for candidate: Candidate) -> ActionKind {
        candidate.proposedAction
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
            if let followed, results.contains(where: \.outcome.didRemove) {
                try? environment.suggestions.dismiss(followed.id)
            }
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
        followed = nil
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
