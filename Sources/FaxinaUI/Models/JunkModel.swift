import FaxinaCore
import Foundation
import Observation

/// The caches of apps: look, choose, check again, confirm, clean.
///
/// It has no way of its own to remove anything, nor to force an app to close.
@MainActor @Observable
public final class JunkModel {
    public enum Phase: Equatable {
        case idle
        case scanning
        case results
        /// The chosen caches are being checked again, before asking.
        case checking
        case confirming(CacheReview)
        case cleaning(CacheReview)
        /// `stoppedEarly`: some confirmed caches were not reached.
        case done(CacheReview, [CacheResult], stoppedEarly: Bool)
    }

    public private(set) var phase: Phase = .idle
    public private(set) var found: CacheScanResult?
    /// Paths of the chosen caches, open apps included: they count again once closed.
    private var selection: Set<String> = []
    /// Paths of the caches whose app is open.
    public private(set) var open: Set<String> = []
    /// Paths of the caches whose app was asked to close, or is being measured again.
    public private(set) var waiting: Set<String> = []
    /// Paths of the caches whose app closed and that were not measured again yet.
    private var stale: Set<String> = []
    public private(set) var progress = ""
    public private(set) var isStopping = false
    /// macOS did not let the caches be read.
    public private(set) var needsAccess = false
    public var errorMessage: String?

    /// Something else is being removed: only one screen acts at a time.
    var isBlocked: () -> Bool = { false }
    var onCleaned: () -> Void = {}
    /// How long an app may take to close, and to finish writing after that.
    var patience = Duration.seconds(20)
    var settling = Duration.seconds(1)

    private let environment: AppEnvironment
    private var cleaner: CacheCleaner?
    private var stopScan: (() -> Void)?
    private var cleaning: Task<[CacheResult], any Error>?
    /// Changes whenever what is running stops mattering.
    private var generation = 0

    public init(environment: AppEnvironment = .live) {
        self.environment = environment
    }

    /// While true, quitting would cut a removal in half.
    public var isCleaning: Bool {
        if case .cleaning = phase { true } else { false }
    }

    private var applications: [URL] {
        [environment.applications, environment.home.appendingPathComponent("Applications", isDirectory: true)]
    }

    // MARK: - Scan

    public func scan() async {
        guard !isCleaning else { return }
        stopScan?()
        let run = start(.scanning)
        found = nil
        selection = []
        open = []
        stale = []
        do {
            let scanner = try scanner()
            let report = reporter(run)
            let task = Task.detached { try scanner.scan(progress: report) }
            stopScan = { task.cancel() }
            let result = try await task.value
            guard run == generation else { return }
            found = result
            open = Set(result.items.filter(isOpen).map(\.path))
            // Only what the app surely creates again comes chosen.
            selection = Set(result.items.filter { $0.action == .delete && !open.contains($0.path) }.map(\.path))
            phase = .results
        } catch {
            guard run == generation else { return }
            phase = .idle
            needsAccess = error as? CacheScanError == .needsAccess
            errorMessage = message(for: error)
        }
    }

    private func scanner() throws -> CacheScanner {
        try CacheScanner(config: environment.scanConfig(), home: environment.home, applications: applications)
    }

    // MARK: - Open apps

    private func isOpen(_ item: CacheItem) -> Bool { item.bundleIDs.contains(where: environment.isRunning) }

    /// Called now and then while the list is on screen. What a closed app left is
    /// measured again: apps write on the way out.
    public func refreshOpen() async {
        guard case .results = phase, let found else { return }
        let now = Set(found.items.filter(isOpen).map(\.path))
        if now != open {
            stale.formUnion(open.subtracting(now))
            open = now
        }
        for item in found.items where stale.contains(item.path) && !now.contains(item.path) {
            guard waiting.insert(item.path).inserted else { continue }
            await measureAgain(item)
            waiting.remove(item.path)
        }
    }

    /// Names of the apps that "Encerrar" would close.
    func openApps(_ item: CacheItem) -> [String] {
        item.bundleIDs.filter(environment.isRunning).map { item.appNames[$0] ?? item.name }
    }

    /// Asks the app to close, as Command-Q does. It may refuse, or ask to save first.
    public func quit(_ item: CacheItem) async {
        guard case .results = phase, open.contains(item.path), waiting.insert(item.path).inserted else { return }
        defer { waiting.remove(item.path) }
        for id in item.bundleIDs where environment.isRunning(id) { environment.quit(id) }
        let limit = ContinuousClock.now + patience
        while isOpen(item), ContinuousClock.now < limit { try? await Task.sleep(for: .milliseconds(200)) }
        guard !isOpen(item) else {
            guard case .results = phase else { return }
            errorMessage = "\(DisplayText.printable(item.name)) continua aberto. Veja se ele está perguntando algo."
            return
        }
        guard found?.items.contains(where: { $0.path == item.path }) == true else { return }
        open.remove(item.path)
        stale.insert(item.path)
        // Whoever closes an app here wants its cache gone.
        if item.action == .delete { selection.insert(item.path) }
        await measureAgain(item)
    }

    /// When the list leaves the screen meanwhile, the item stays `stale` for later.
    private func measureAgain(_ item: CacheItem) async {
        try? await Task.sleep(for: settling)
        do {
            let scanner = try scanner()
            let again = try await Task.detached { try scanner.refresh(item) }.value
            guard case .results = phase, let index = found?.items.firstIndex(where: { $0.path == item.path }) else { return }
            stale.remove(item.path)
            if let again {
                // A whole new scan may have finished first.
                if again.seenAt > found?.items[index].seenAt ?? .distantPast { found?.items[index] = again }
            } else {
                found?.items.remove(at: index)
                selection.remove(item.path)
            }
        } catch {
            guard case .results = phase else { return }
            stale.remove(item.path)
            selection.remove(item.path)
            errorMessage = message(for: error)
        }
    }

    // MARK: - Choice

    /// An open app, or one being measured again, cannot be chosen.
    public func canChoose(_ item: CacheItem) -> Bool {
        ![open, waiting, stale].contains { $0.contains(item.path) }
    }

    public func isSelected(_ item: CacheItem) -> Bool { canChoose(item) && selection.contains(item.path) }

    public func set(_ items: [CacheItem], selected: Bool) {
        guard case .results = phase else { return }
        let paths = items.filter(canChoose).map(\.path)
        if selected { selection.formUnion(paths) } else { selection.subtract(paths) }
    }

    public var selectedItems: [CacheItem] { found?.items.filter(isSelected) ?? [] }

    // MARK: - Check, confirm, clean

    public func review() async {
        let chosen = selectedItems
        guard case .results = phase, !chosen.isEmpty else { return }
        guard !isBlocked() else {
            errorMessage = FileMoveModel.blockedMessage
            return
        }
        let run = start(.checking)
        do {
            let cleaner = try CacheCleaner(
                config: environment.applyConfig(), home: environment.home, applications: applications,
                history: environment.history, remover: Remover(trash: environment.trash),
                isRunning: environment.isRunning)
            let review = try await Task.detached { try cleaner.review(chosen) }.value
            guard run == generation else { return }
            self.cleaner = cleaner
            phase = .confirming(review)
        } catch {
            guard run == generation else { return }
            phase = .results
            errorMessage = message(for: error)
        }
    }

    /// The only path to `CacheCleaner.apply`: from the confirmation on screen.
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
        let task = Task.detached { try cleaner.apply(review, progress: report) }
        cleaning = task
        defer { cleaning = nil }
        do {
            let results = try await task.value
            finish(review, results, stoppedEarly: results.count < review.items.count)
        } catch {
            errorMessage = message(for: error)
            var done: [CacheResult] = []
            if case CacheCleaner.Failure.historyUnavailable(_, let results) = error { done = results }
            finish(review, done, stoppedEarly: true)
        }
    }

    /// Leaves the caches not reached yet as they are. The one being removed finishes first.
    public func stop() {
        guard isCleaning else { return }
        isStopping = true
        cleaning?.cancel()
    }

    private func finish(_ review: CacheReview, _ results: [CacheResult], stoppedEarly: Bool) {
        found = nil
        selection = []
        phase = .done(review, results, stoppedEarly: stoppedEarly)
        onCleaned()
    }

    /// Chosen caches with no result. Results come in the order of the items.
    static func kept(_ review: CacheReview, _ results: [CacheResult]) -> [(path: String, reason: String)] {
        review.refused.map { ($0.path, $0.reason) }
            + review.items.dropFirst(results.count).map { ($0.path, "Não processado: a limpeza parou antes.") }
    }

    /// Gives up what has not acted yet.
    public func cancel() {
        switch phase {
        case .scanning:
            stopScan?()
            _ = start(.idle)
        case .checking, .confirming:
            _ = start(.results)
        case .idle, .results, .cleaning, .done:
            break
        }
        cleaner = nil
    }

    /// Forgets the results, after the configuration changed.
    public func reset() {
        guard !isCleaning else { return }
        stopScan?()
        _ = start(.idle)
        cleaner = nil
        found = nil
        selection = []
        open = []
        stale = []
    }

    private func start(_ next: Phase) -> Int {
        generation += 1
        phase = next
        progress = ""
        errorMessage = nil
        needsAccess = false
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
