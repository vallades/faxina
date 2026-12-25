import FaxinaCore
import Foundation
import Observation

/// Large personal files: scan, choose, check again, confirm, move to the Trash.
///
/// Nothing ever comes chosen, and `FileTrasher` cannot delete for good.
@MainActor @Observable
public final class LargeFilesModel {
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

    enum MinimumSize: Int64, CaseIterable {
        case fifty = 50_000_000
        case hundred = 100_000_000
        case fiveHundred = 500_000_000
        case thousand = 1_000_000_000

        static let scanned = MinimumSize.fifty
    }

    enum Age: Int, CaseIterable {
        case any = 0
        case month = 1
        case halfYear = 6
        case year = 12
    }

    public private(set) var phase: Phase = .idle
    public private(set) var result: FileScanResult?
    /// Paths of the chosen files.
    public private(set) var selection: Set<String> = []
    public private(set) var progress = ""
    public var errorMessage: String?

    /// `nil` shows every kind.
    var kind: FileKind?
    var minimumSize = MinimumSize.hundred
    var age = Age.any

    private let environment: AppEnvironment
    private let scannedSize: Int64
    private var trasher: FileTrasher?
    private var scanning: Task<FileScanResult, any Error>?
    private var moving: Task<[FileResult], any Error>?
    public private(set) var isStopping = false
    /// Changes whenever what is running stops mattering.
    private var generation = 0

    public convenience init(environment: AppEnvironment = .live) {
        self.init(environment: environment, scannedSize: MinimumSize.scanned.rawValue)
    }

    init(environment: AppEnvironment, scannedSize: Int64) {
        self.environment = environment
        self.scannedSize = scannedSize
    }

    /// While true, the engine holds the configuration it started with.
    public var isMoving: Bool {
        if case .moving = phase { true } else { false }
    }

    // MARK: - Scan

    public func scan() async {
        guard !isMoving else { return }
        let run = start(.scanning)
        result = nil
        selection = []
        do {
            let config = try environment.scanConfig()
            try ConfigStore.validateFileRoots(config.fileRoots ?? [], home: environment.home)
            let scanner = FileScanner(config: config, minimumSize: scannedSize, home: environment.home)
            let report = reporter(run)
            let task = Task.detached { try await scanner.scan(progress: report) }
            scanning = task
            let found = try await task.value
            guard run == generation else { return }
            result = found
            phase = .results
        } catch {
            guard run == generation else { return }
            phase = .idle
            errorMessage = message(for: error)
        }
    }

    // MARK: - Choice

    func visibleFiles(now: Date = Date()) -> [FoundFile] {
        filtered(result?.files ?? [], now: now)
    }

    func filtered(_ files: [FoundFile], now: Date) -> [FoundFile] {
        let limit = Calendar.current.date(byAdding: .month, value: -age.rawValue, to: now) ?? now
        return files.filter { file in
            (kind == nil || file.kind == kind)
                && file.size >= minimumSize.rawValue
                && (age == .any || file.lastActivity < limit)
        }
    }

    public func set(_ file: FoundFile, selected: Bool) {
        guard case .results = phase else { return }
        if selected { selection.insert(file.path) } else { selection.remove(file.path) }
    }

    public func clearSelection() {
        guard case .results = phase else { return }
        selection = []
    }

    /// Everything chosen, also what the filters hide now.
    public var selectedFiles: [FoundFile] {
        (result?.files ?? []).filter { selection.contains($0.path) }
    }

    // MARK: - Check, confirm, move

    public func review() async {
        let files = selectedFiles
        guard case .results = phase, !files.isEmpty else { return }
        let run = start(.checking)
        do {
            let config = try environment.applyConfig()
            try ConfigStore.validateFileRoots(config.fileRoots ?? [], home: environment.home)
            let trasher = FileTrasher(
                config: config, history: environment.history, trash: environment.trash, home: environment.home)
            let review = try await Task.detached { try trasher.review(files) }.value
            guard run == generation else { return }
            self.trasher = trasher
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
        // A folder protected while the question was on screen must count.
        do {
            guard try environment.applyConfig() == trasher.config else {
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

    /// What left its place is no longer listed nor chosen.
    private func finish(_ review: FileReview, _ results: [FileResult], stoppedEarly: Bool) {
        let gone = Set(
            results.filter {
                switch $0.outcome {
                case .trashed, .partial, .deleted: true
                case .refused, .failed: false
                }
            }.map(\.file.path))
        result?.files.removeAll { gone.contains($0.path) }
        selection = []
        phase = .done(review, results, stoppedEarly: stoppedEarly)
    }

    /// Chosen files with no result. Results come in the order of the items.
    static func kept(_ review: FileReview, _ results: [FileResult]) -> [(path: String, reason: String)] {
        review.refused.map { ($0.path, $0.reason) }
            + review.items.dropFirst(results.count).map { ($0.path, "Não processado: parou antes.") }
    }

    public func backToResults() {
        guard case .done = phase else { return }
        _ = start(result == nil ? .idle : .results)
    }

    /// Gives up what has not acted yet.
    public func cancel() {
        switch phase {
        case .scanning:
            scanning?.cancel()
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
        scanning?.cancel()
        _ = start(.idle)
        trasher = nil
        result = nil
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
