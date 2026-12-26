import FaxinaCore
import Foundation
import Observation

/// What apps leave behind, that is caches, old logs and old installers: look, choose, check again, confirm, clean.
///
/// It has no way of its own to remove anything, nor to force an app to close.
@MainActor @Observable
public final class JunkModel {
    public enum Phase: Equatable {
        case idle
        case scanning
        case results
        /// The chosen items are being checked again, before asking.
        case checking
        case confirming(JunkReview)
        case cleaning(JunkReview)
        /// `stoppedEarly`: some confirmed items were not reached.
        case done(JunkReview, JunkResults, stoppedEarly: Bool)
    }

    public private(set) var phase: Phase = .idle
    public private(set) var found: JunkScanResult?
    /// When the search that gave `found` ended.
    private(set) var foundAt: Date?
    /// What came chosen from the search, and is still listed.
    private var suggested: Set<String> = []
    /// What is chosen is not what came chosen.
    var isEdited: Bool { selection != suggested }
    /// Paths of the chosen caches, folders of logs and installers, open apps included: they count again once closed.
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
    /// The files and folders that left their place.
    var onCleaned: (_ gone: Set<String>) -> Void = { _ in }
    /// Copies that other screens compared.
    var known = KnownCopies()
    /// Of the installers being confirmed, the ones that would leave no copy of a content
    /// that had more than one.
    private(set) var lastCopies: [String] = []
    /// How long an app may take to close, and to finish writing after that.
    var patience = Duration.seconds(20)
    var settling = Duration.seconds(1)

    private let environment: AppEnvironment
    private var cleaner: JunkCleaner?
    private var stopScan: (() -> Void)?
    private var cleaning: Task<JunkResults, Never>?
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
        suggested = []
        open = []
        stale = []
        do {
            let scanner = try JunkScanner(
                config: environment.scanConfig(), home: environment.home, applications: applications)
            let report = reporter(run)
            let task = Task.detached { try scanner.scan(progress: report) }
            stopScan = { task.cancel() }
            let result = try await task.value
            guard run == generation else { return }
            // With nothing else to show, the reason is all there is to say.
            if result.isEmpty, let error = result.cacheError { throw error }
            found = result
            foundAt = Date()
            needsAccess = result.cacheError == .needsAccess
            errorMessage = result.cacheError.map { message(for: $0) }
            open = Set(result.caches.items.filter(isOpen).map(\.path))
            // Only what the app surely creates again comes chosen.
            suggested = Set(result.caches.items.filter { $0.action == .delete && !open.contains($0.path) }.map(\.path))
            selection = suggested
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
        let now = Set(found.caches.items.filter(isOpen).map(\.path))
        if now != open {
            stale.formUnion(open.subtracting(now))
            open = now
        }
        for item in found.caches.items where stale.contains(item.path) && !now.contains(item.path) {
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
        guard found?.caches.items.contains(where: { $0.path == item.path }) == true else { return }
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
            guard case .results = phase, let index = found?.caches.items.firstIndex(where: { $0.path == item.path }) else { return }
            stale.remove(item.path)
            if let again {
                // A whole new scan may have finished first.
                if again.seenAt > found?.caches.items[index].seenAt ?? .distantPast { found?.caches.items[index] = again }
            } else {
                found?.caches.items.remove(at: index)
                forgetChoice([item.path])
            }
        } catch {
            guard case .results = phase else { return }
            stale.remove(item.path)
            forgetChoice([item.path])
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

    public var selectedItems: [CacheItem] { found?.caches.items.filter(isSelected) ?? [] }

    /// Of a folder of logs or of an installer.
    func isSelected(_ id: String) -> Bool { selection.contains(id) }

    func set(_ id: String, selected: Bool) {
        guard case .results = phase else { return }
        if selected { selection.insert(id) } else { selection.remove(id) }
    }

    public var selectedLogs: [LogGroup] { found?.logs.filter { selection.contains($0.id) } ?? [] }
    public var selectedInstallers: [Installer] { found?.installers.filter { selection.contains($0.id) } ?? [] }

    /// Files count one by one, as they are confirmed.
    var selectedCount: Int {
        selectedItems.count + selectedLogs.reduce(0) { $0 + $1.files.count } + selectedInstallers.count
    }

    var selectedSize: Int64 {
        selectedItems.reduce(0) { $0 + $1.size }
            + FoundFile.space(of: selectedLogs.flatMap(\.files) + selectedInstallers.map(\.file))
    }

    // MARK: - Check, confirm, clean

    public func review() async {
        let chosen = selectedItems
        let logs = selectedLogs.flatMap(\.files)
        let installers = selectedInstallers.map(\.file)
        guard case .results = phase, selectedCount > 0 else { return }
        guard !isBlocked() else {
            errorMessage = FileMoveModel.blockedMessage
            return
        }
        let run = start(.checking)
        do {
            let cleaner = try JunkCleaner(
                config: environment.applyConfig(), home: environment.home, applications: applications,
                history: environment.history, trash: environment.trash, isRunning: environment.isRunning)
            let review = try await Task.detached {
                try cleaner.review(caches: chosen, logs: logs, installers: installers)
            }.value
            guard run == generation else { return }
            self.cleaner = cleaner
            lastCopies = known.last(in: review.installers)
            phase = .confirming(review)
        } catch {
            guard run == generation else { return }
            phase = .results
            errorMessage = message(for: error)
        }
    }

    /// The only path to `JunkCleaner.apply`: from the confirmation on screen.
    public func confirm() async {
        guard case .confirming(let review) = phase, review.count > 0, let cleaner else { return }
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
        // Other screens may have moved the copy that would stay.
        guard Set(known.last(in: review.installers)).isSubset(of: lastCopies) else {
            cancel()
            errorMessage = KnownCopies.changedMessage
            return
        }
        let run = start(.cleaning(review))
        self.cleaner = nil
        isStopping = false
        let report = reporter(run)
        let task = Task.detached { cleaner.apply(review, progress: report) }
        cleaning = task
        defer { cleaning = nil }
        let results = await task.value
        errorMessage = results.failure
        finish(review, results)
    }

    /// Leaves the items not reached yet as they are. The one being removed finishes first.
    public func stop() {
        guard isCleaning else { return }
        isStopping = true
        cleaning?.cancel()
    }

    private func finish(_ review: JunkReview, _ results: JunkResults) {
        found = nil
        selection = []
        suggested = []
        phase = .done(
            review, results, stoppedEarly: results.failure != nil || results.count < review.count)
        onCleaned(
            Set(
                results.rows.filter(\.outcome.didRemove).map(\.path)))
    }

    /// Not the doing of the person, so it does not count as a choice.
    private func forgetChoice(_ paths: Set<String>) {
        selection.subtract(paths)
        suggested.subtract(paths)
    }

    /// Another screen moved these files and folders: they are no longer listed here. What is being
    /// confirmed is checked again by the engine.
    func note(gone: Set<String>) {
        found?.installers.removeAll { gone.contains($0.id) }
        found?.caches.items.removeAll { gone.contains($0.path) }
        forgetChoice(gone)
    }

    /// Chosen items with no result. Results come in the order of the items.
    static func kept(_ review: JunkReview, _ results: JunkResults) -> [(path: String, reason: String)] {
        let missed =
            review.caches.items.dropFirst(results.caches.count).map(\.path)
            + review.logs.items.dropFirst(results.logs.count).map(\.path)
            + review.installers.items.dropFirst(results.installers.count).map(\.path)
        return review.refused.map { ($0.path, $0.reason) }
            + missed.map { ($0, "Não processado: a limpeza parou antes.") }
    }

    /// Every confirmed item went, and none was refused.
    static func isClean(_ review: JunkReview, _ results: JunkResults, stoppedEarly: Bool) -> Bool {
        !stoppedEarly && results.count > 0 && kept(review, results).isEmpty && results.rows.allSatisfy(\.outcome.isDone)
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
        suggested = []
        open = []
        stale = []
    }

    private func start(_ next: Phase) -> Int {
        generation += 1
        if case .cleaning = next {} else { lastCopies = [] }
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

/// One line of what was confirmed or done, of any kind.
struct JunkRow: Equatable {
    var path: String
    var size: Int64
    var outcome: ApplyResult.Outcome
}

extension JunkResults {
    var rows: [JunkRow] {
        caches.map { JunkRow(path: $0.item.path, size: $0.item.size, outcome: $0.outcome) }
            + (logs + installers).map { JunkRow(path: $0.file.path, size: $0.file.size, outcome: $0.outcome) }
    }
}

extension JunkScanResult {
    var size: Int64 {
        caches.items.reduce(0) { $0 + $1.size }
            + FoundFile.space(of: logs.flatMap(\.files) + installers.map(\.file))
    }
}
