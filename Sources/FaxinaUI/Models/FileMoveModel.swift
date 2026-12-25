import FaxinaCore
import Foundation
import Observation

/// What every screen of personal files shares: look, choose, check again, confirm,
/// move to the Trash. Each screen adds what it looks for and how to choose.
///
/// Nothing ever comes chosen, and `FileTrasher` cannot delete for good.
@MainActor @Observable
public class FileMoveModel {
    public enum Phase: Equatable {
        case idle
        case scanning
        case results
        /// The chosen files are being checked again, before asking.
        case checking
        case confirming(FileReview)
        case moving(FileReview)
        /// `stoppedEarly`: the engine gave up, so some confirmed files have no result.
        case done(FileReview, [FileResult], stoppedEarly: Bool)
    }

    typealias Report = @Sendable (String) -> Void

    public private(set) var phase: Phase = .idle
    public private(set) var progress = ""
    public private(set) var isStopping = false
    public var errorMessage: String?

    /// Something else is being removed. Two screens at once could each move the copy
    /// that the other one counts on.
    var isBlocked: () -> Bool = { false }
    /// What left its place, and what is left of each group of copies it was in.
    var onMoved: (_ gone: Set<String>, _ left: [Set<String>]) -> Void = { _, _ in }
    /// Of the files being confirmed, the ones that would leave no copy of a content
    /// whose other copies already went to the Trash, from any screen.
    private(set) var lastCopies: [String] = []
    /// What is left of each group that already lost a copy.
    private var copiesLeft: [Set<String>] = []
    /// What other screens moved while this one was looking.
    private var goneWhileLooking: Set<String> = []

    let environment: AppEnvironment
    private var trasher: FileTrasher?
    private var stopScan: (() -> Void)?
    private var moving: Task<[FileResult], any Error>?
    /// Changes whenever what is running stops mattering.
    private var generation = 0

    init(in environment: AppEnvironment) {
        self.environment = environment
    }

    /// While true, the engine holds the configuration it started with.
    public var isMoving: Bool {
        if case .moving = phase { true } else { false }
    }

    // MARK: - What each screen provides

    /// The configuration with the folders this screen looks in.
    func scope(_ config: Config) -> Config { config }
    var hasResults: Bool { false }
    /// Also forgets the choice.
    func forgetResults() {}
    func lists(anyOf paths: Set<String>) -> Bool { false }
    /// These files left their place. Only the choices they were part of are dropped.
    func remove(_ gone: Set<String>) {}
    func clearChoice() {}
    /// By group of copies that would lose some of `gone`, what stays.
    func copies(leftAfter gone: Set<String>) -> [Set<String>] { [] }

    // MARK: - Look

    /// Runs `search` and hands what it finds to `store`, unless given up meanwhile.
    func look<Found: Sendable>(
        _ search: @escaping @Sendable (Config, URL, @escaping Report) async throws -> Found,
        store: (Found) -> Void
    ) async {
        guard !isMoving else { return }
        stopScan?()
        let run = start(.scanning)
        forgetResults()
        goneWhileLooking = []
        do {
            let config = scope(try environment.scanConfig())
            let home = environment.home
            try ConfigStore.validateFileRoots(config.fileRoots ?? [], home: home)
            let report = reporter(run)
            let task = Task.detached { try await search(config, home, report) }
            stopScan = { task.cancel() }
            // Given up while the configuration was being read.
            if run != generation { task.cancel() }
            let found = try await task.value
            guard run == generation else { return }
            store(found)
            if lists(anyOf: goneWhileLooking) { remove(goneWhileLooking) }
            phase = .results
        } catch {
            guard run == generation else { return }
            phase = .idle
            errorMessage = message(for: error)
        }
    }

    // MARK: - Check, confirm, move

    func check(_ review: @escaping @Sendable (FileTrasher) throws -> FileReview) async {
        guard case .results = phase else { return }
        guard !isBlocked() else {
            errorMessage = Self.blockedMessage
            return
        }
        let run = start(.checking)
        do {
            let config = scope(try environment.applyConfig())
            try ConfigStore.validateFileRoots(config.fileRoots ?? [], home: environment.home)
            let trasher = FileTrasher(
                config: config, history: environment.history, trash: environment.trash, home: environment.home)
            let review = try await Task.detached { try review(trasher) }.value
            guard run == generation else { return }
            self.trasher = trasher
            lastCopies = Self.lastCopies(in: review, copiesLeft)
            phase = .confirming(review)
        } catch {
            guard run == generation else { return }
            phase = .results
            errorMessage = message(for: error)
        }
    }

    /// The only path to `FileTrasher.apply`: from the confirmation on screen.
    public func confirm() async {
        guard case .confirming(let review) = phase, !review.items.isEmpty, let trasher else { return }
        guard !isBlocked() else {
            cancel()
            errorMessage = Self.blockedMessage
            return
        }
        // A folder protected while the question was on screen must count.
        do {
            guard scope(try environment.applyConfig()) == trasher.config else {
                cancel()
                errorMessage = "A configuração mudou desde a conferência. Nada foi movido: confira de novo."
                return
            }
        } catch {
            cancel()
            errorMessage = message(for: error)
            return
        }
        let run = start(.moving(review))
        self.trasher = nil
        let report = reporter(run)
        isStopping = false
        let task = Task.detached { try trasher.apply(review, progress: report) }
        moving = task
        defer { moving = nil }
        do {
            let results = try await task.value
            finish(review, results, stoppedEarly: results.count < review.items.count)
        } catch {
            errorMessage = message(for: error)
            var done: [FileResult] = []
            if case FileTrasher.Failure.historyUnavailable(_, let results) = error { done = results }
            finish(review, done, stoppedEarly: true)
        }
    }

    /// Leaves the files not reached yet where they are. The one being moved now
    /// finishes first.
    public func stop() {
        guard isMoving else { return }
        isStopping = true
        moving?.cancel()
    }

    private func finish(_ review: FileReview, _ results: [FileResult], stoppedEarly: Bool) {
        let gone = Set(
            results.filter {
                switch $0.outcome {
                case .trashed, .partial, .deleted: true
                case .refused, .failed: false
                }
            }.map(\.file.path))
        let left = copies(leftAfter: gone)
        remove(gone)
        clearChoice()
        onMoved(gone, left)
        phase = .done(review, results, stoppedEarly: stoppedEarly)
    }

    func noteCopies(gone: Set<String>, left: [Set<String>]) {
        var known = copiesLeft.map { $0.subtracting(gone) }
        for group in left {
            let same = known.filter { !$0.isDisjoint(with: group) }
            known.removeAll { !$0.isDisjoint(with: group) }
            known.append(same.reduce(group) { $0.union($1) }.subtracting(gone))
        }
        copiesLeft = known.filter { !$0.isEmpty }
    }

    /// Another screen moved these files: they are no longer listed here.
    func note(gone: Set<String>, left: [Set<String>]) {
        noteCopies(gone: gone, left: left)
        if case .scanning = phase { goneWhileLooking.formUnion(gone) }
        guard lists(anyOf: gone) else { return }
        switch phase {
        case .checking, .confirming:
            cancel()
            errorMessage = "Outra tela moveu arquivos desta lista. Nada foi movido aqui: confira de novo."
        case .idle, .scanning, .results, .moving, .done:
            break
        }
        remove(gone)
    }

    /// A file with a keeper is no last copy: the keeper was compared with it.
    private static func lastCopies(in review: FileReview, _ copiesLeft: [Set<String>]) -> [String] {
        let leaving = Set(review.items.map(\.path).filter { review.keepers[$0] == nil })
        var info = stat()
        return copiesLeft.flatMap { group in
            // One removed outside Faxina does not count as a copy that stays.
            let there = group.filter { lstat($0, &info) == 0 }
            return there.isSubset(of: leaving) ? there.sorted() : []
        }
    }

    static let blockedMessage = "Outra tela está removendo itens. Espere terminar e tente de novo."

    /// Chosen files with no result. Results come in the order of the items.
    static func kept(_ review: FileReview, _ results: [FileResult]) -> [(path: String, reason: String)] {
        review.refused.map { ($0.path, $0.reason) }
            + review.items.dropFirst(results.count).map { ($0.path, "Não processado: parou antes.") }
    }

    public func backToResults() {
        guard case .done = phase else { return }
        _ = start(hasResults ? .results : .idle)
    }

    /// Gives up what has not acted yet.
    public func cancel() {
        switch phase {
        case .scanning:
            stopScan?()
            _ = start(.idle)
        case .checking, .confirming:
            _ = start(.results)
        case .idle, .results, .moving, .done:
            break
        }
        trasher = nil
    }

    /// Forgets the results, after the configuration changed.
    public func reset() {
        guard !isMoving else { return }
        stopScan?()
        _ = start(.idle)
        trasher = nil
        forgetResults()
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
