import FaxinaCore
import Foundation
import Observation

/// Caches of developer tools and old Git LFS files: look, choose, simulate again, confirm,
/// run the command of each tool. Nothing ever comes chosen.
@MainActor @Observable
public final class ToolsModel {
    public enum Phase: Equatable {
        case idle
        case scanning
        case results
        /// The chosen commands are being simulated again, before asking.
        case checking
        case confirming(ToolReview)
        case cleaning(ToolReview)
        /// `stoppedEarly`: some confirmed commands did not run.
        case done(ToolReview, [ToolResult], stoppedEarly: Bool)
    }

    public private(set) var phase: Phase = .idle
    public private(set) var found: ToolScanResult?
    private var selection: Set<String> = []
    public private(set) var progress = ""
    public private(set) var isStopping = false
    public var errorMessage: String?

    /// Something else is being removed: only one screen acts at a time.
    var isBlocked: () -> Bool = { false }
    var onCleaned: () -> Void = {}

    private let environment: AppEnvironment
    private var cleaner: ToolCleaner?
    private var stopWork: (() -> Void)?
    private var cleaning: Task<Result<[ToolResult], any Error>, Never>?
    /// Changes whenever what is running stops mattering.
    private var generation = 0

    public init(environment: AppEnvironment = .live) {
        self.environment = environment
    }

    /// While true, quitting would cut a command in half.
    public var isCleaning: Bool {
        if case .cleaning = phase { true } else { false }
    }

    // MARK: - Scan

    public func scan() async {
        guard !isCleaning else { return }
        stopWork?()
        let run = start(.scanning)
        found = nil
        selection = []
        do {
            let scanner = ToolScanner(
                config: try environment.scanConfig(), home: environment.home, programFolders: environment.toolFolders)
            let report = reporter(run)
            let task = Task.detached { try scanner.scan(progress: report) }
            stopWork = { task.cancel() }
            let result = try await task.value
            guard run == generation else { return }
            found = result
            phase = .results
        } catch {
            guard run == generation else { return }
            phase = .idle
            errorMessage = message(for: error)
        }
    }

    // MARK: - Choice

    public func isSelected(_ item: ToolItem) -> Bool { selection.contains(item.id) }

    public func set(_ item: ToolItem, selected: Bool) {
        guard case .results = phase else { return }
        if selected { selection.insert(item.id) } else { selection.remove(item.id) }
    }

    public var selectedItems: [ToolItem] { found?.items.filter(isSelected) ?? [] }

    // MARK: - Check, confirm, run

    public func review() async {
        let chosen = selectedItems
        guard case .results = phase, !chosen.isEmpty else { return }
        guard !isBlocked() else {
            errorMessage = FileMoveModel.blockedMessage
            return
        }
        let run = start(.checking)
        do {
            let cleaner = ToolCleaner(
                config: try environment.applyConfig(), home: environment.home, history: environment.history,
                programFolders: environment.toolFolders)
            let task = Task.detached { try cleaner.review(chosen) }
            stopWork = { task.cancel() }
            let review = try await task.value
            guard run == generation else { return }
            self.cleaner = cleaner
            phase = .confirming(review)
        } catch {
            guard run == generation else { return }
            phase = .results
            errorMessage = message(for: error)
        }
    }

    /// The only path to `ToolCleaner.apply`: from the confirmation on screen.
    public func confirm() async {
        guard case .confirming(let review) = phase, !review.items.isEmpty, let cleaner else { return }
        guard !isBlocked() else {
            cancel()
            errorMessage = FileMoveModel.blockedMessage
            return
        }
        // A folder protected while the question was on screen must count.
        do {
            guard try environment.applyConfig() == cleaner.config else {
                cancel()
                errorMessage = "A configuração mudou desde a conferência. Nada foi removido: confira de novo."
                return
            }
        } catch {
            cancel()
            errorMessage = message(for: error)
            return
        }
        let run = start(.cleaning(review))
        self.cleaner = nil
        isStopping = false
        let report = reporter(run)
        let task = Task.detached { Result { try cleaner.apply(review, progress: report) } }
        cleaning = task
        defer { cleaning = nil }
        var results: [ToolResult] = []
        switch await task.value {
        case .success(let done): results = done
        case .failure(let error):
            if case ToolCleaner.Failure.historyUnavailable(_, let done) = error { results = done }
            errorMessage = message(for: error)
        }
        found = nil
        selection = []
        phase = .done(review, results, stoppedEarly: results.count < review.items.count || errorMessage != nil)
        if results.contains(where: { $0.freed > 0 }) { onCleaned() }
    }

    /// Leaves the commands not started yet. The one running finishes first.
    public func stop() {
        guard isCleaning else { return }
        isStopping = true
        cleaning?.cancel()
    }

    /// Gives up what has not acted yet.
    public func cancel() {
        switch phase {
        case .scanning:
            stopWork?()
            _ = start(.idle)
        case .checking, .confirming:
            stopWork?()
            _ = start(.results)
        case .idle, .results, .cleaning, .done:
            break
        }
        cleaner = nil
    }

    /// Forgets the results, after the configuration changed.
    public func reset() {
        guard !isCleaning else { return }
        stopWork?()
        _ = start(.idle)
        cleaner = nil
        found = nil
        selection = []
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
