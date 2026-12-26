import FaxinaCore
import Foundation
import Observation

/// Taking apps out with what they left: look, choose, check again, confirm, move.
///
/// It has no way of its own to move anything, nor to force an app to close.
@MainActor @Observable
public final class UninstallModel {
    public enum Phase: Equatable {
        case idle
        case scanning
        case results
        /// The chosen apps are being measured and checked again, before asking.
        case checking
        case confirming(UninstallReview)
        case moving(UninstallReview)
        /// `stoppedEarly`: some confirmed items were not reached.
        case done(UninstallReview, UninstallResults, stoppedEarly: Bool)
    }

    enum Order: String, CaseIterable, Identifiable {
        case size, name, use
        var id: String { rawValue }
    }

    public private(set) var phase: Phase = .idle
    public private(set) var found: AppScanResult?
    /// Paths of the chosen apps, open ones included: they count again once closed.
    private var chosen: Set<String> = []
    /// Leftovers that are not as they came: with proof they come chosen, the others do not.
    private var flipped: Set<String> = []
    public private(set) var open: Set<String> = []
    /// Apps that were asked to close.
    public private(set) var waiting: Set<String> = []
    public private(set) var progress = ""
    public private(set) var isStopping = false
    public var errorMessage: String?
    var search = ""
    var order = Order.size
    /// Apps whose leftovers are on screen.
    var expanded: Set<String> = []

    /// Something else is being removed: only one screen acts at a time.
    var isBlocked: () -> Bool = { false }
    /// What left its place.
    var onMoved: (_ gone: Set<String>) -> Void = { _ in }
    /// How long an app may take to close.
    var patience = Duration.seconds(20)

    private let environment: AppEnvironment
    private var uninstaller: AppUninstaller?
    /// What the person chose, with what was refused when checking: in the question on
    /// screen, and in the last one that was confirmed.
    private var asking: [UninstallChoice] = []
    private var asked: [UninstallChoice] = []
    /// Where giving up the question leads.
    private var before = Phase.idle
    private var stopScan: (() -> Void)?
    private var moving: Task<UninstallResults, Never>?
    /// Changes whenever what is running stops mattering.
    private var generation = 0

    public init(environment: AppEnvironment = .live) {
        self.environment = environment
    }

    /// While true, quitting would leave an app half taken out.
    public var isMoving: Bool { if case .moving = phase { true } else { false } }

    private func scanner(_ config: Config) -> AppScanner {
        AppScanner(
            config: config, home: environment.home,
            applications: [environment.applications, environment.home.appendingPathComponent("Applications", isDirectory: true)],
            systemLibrary: environment.systemLibrary, caskrooms: environment.caskrooms, copies: environment.appCopies)
    }

    // MARK: - Scan

    public func scan() async {
        guard !isMoving else { return }
        stopScan?()
        let run = start(.scanning)
        found = nil
        chosen = []
        flipped = []
        open = []
        do {
            let scanner = scanner(try environment.scanConfig())
            let report = reporter(run)
            let task = Task.detached { try scanner.scan(progress: report) }
            stopScan = { task.cancel() }
            let result = try await task.value
            guard run == generation else { return }
            found = result
            open = Set(result.items.filter(isOpen).map(\.id))
            phase = .results
        } catch {
            guard run == generation else { return }
            phase = .idle
            errorMessage = message(for: error)
        }
    }

    /// What the screen lists, in the order and with the text the person asked for.
    var listed: [AppItem] {
        let text = search.trimmingCharacters(in: .whitespaces)
        let items = (found?.items ?? []).filter { text.isEmpty || $0.app.name.localizedStandardContains(text) }
        switch order {
        case .size: return items
        case .name:
            return items.sorted { $0.app.name.localizedStandardCompare($1.app.name) == .orderedAscending }
        case .use:
            // What nobody knows about goes last.
            return items.sorted { ($0.app.lastUsed ?? .distantFuture) < ($1.app.lastUsed ?? .distantFuture) }
        }
    }

    // MARK: - Open apps

    private func isOpen(_ item: AppItem) -> Bool { item.app.ids.contains(where: environment.isRunning) }

    /// Called now and then while the list is on screen: apps open and close, and the ones
    /// that need a password leave through the Finder.
    public func refreshOpen() async {
        guard case .results = phase, let items = found?.items else { return }
        open = Set(items.filter(isOpen).map(\.id))
        // Gone, or there again: an update takes the app away for a moment.
        let moved = items.filter { $0.isGone == Self.exists($0.app.path) }
        guard !moved.isEmpty, let config = try? environment.scanConfig() else { return }
        let scanner = scanner(config)
        for item in moved {
            let now = try? await Task.detached { try scanner.refresh(item.app) }.value
            guard case .results = phase, let index = found?.items.firstIndex(where: { $0.id == item.id }) else { return }
            if let now {
                found?.items[index] = now
                // What was chosen is no longer what is there. The person chooses again.
                chosen.remove(item.id)
            } else {
                found?.items.remove(at: index)
                chosen.remove(item.id)
            }
        }
    }

    private static func exists(_ path: String) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: path)) != nil
    }

    /// Asks the app to close, as Command-Q does. It may refuse, or ask to save first.
    public func quit(_ item: AppItem) async {
        guard case .results = phase, open.contains(item.id), waiting.insert(item.id).inserted else { return }
        defer { waiting.remove(item.id) }
        for id in item.app.ids where environment.isRunning(id) { environment.quit(id) }
        let limit = ContinuousClock.now + patience
        while isOpen(item), ContinuousClock.now < limit { try? await Task.sleep(for: .milliseconds(200)) }
        guard case .results = phase else { return }
        guard !isOpen(item) else {
            errorMessage = "\(DisplayText.printable(item.app.name)) continua aberto. Veja se ele está perguntando algo."
            return
        }
        open.remove(item.id)
    }

    // MARK: - Choice

    public func canChoose(_ item: AppItem) -> Bool {
        item.app.block == nil && (item.isGone || !item.app.needsFinder) && !open.contains(item.id) && !waiting.contains(item.id)
    }

    public func isSelected(_ item: AppItem) -> Bool { canChoose(item) && chosen.contains(item.id) }

    public func set(_ item: AppItem, selected: Bool) {
        guard case .results = phase else { return }
        if selected { chosen.insert(item.id) } else { chosen.remove(item.id) }
    }

    /// Whether it goes along when the app does.
    func goesAlong(_ leftover: Leftover) -> Bool { leftover.isCertain != flipped.contains(leftover.path) }

    func set(_ leftover: Leftover, goesAlong: Bool) {
        guard case .results = phase else { return }
        if goesAlong == leftover.isCertain { flipped.remove(leftover.path) } else { flipped.insert(leftover.path) }
    }

    public var selected: [AppItem] { found?.items.filter(isSelected) ?? [] }

    func clear() {
        guard case .results = phase else { return }
        chosen = []
    }

    /// The app and what goes along with it.
    func size(_ item: AppItem) -> Int64 {
        item.size + item.leftovers.filter(goesAlong).reduce(0) { $0 + $1.size }
    }

    // MARK: - Check, confirm, move

    public func review() async {
        let choices = selected.map { item in
            UninstallChoice(app: item.app, leftovers: Set(item.leftovers.filter(goesAlong).map(\.path)))
        }
        guard case .results = phase else { return }
        await review(choices, from: .results)
    }

    private func review(_ choices: [UninstallChoice], from before: Phase) async {
        guard !choices.isEmpty else { return }
        guard !isBlocked() else {
            errorMessage = FileMoveModel.blockedMessage
            return
        }
        let run = start(.checking)
        self.before = before
        do {
            let config = try environment.applyConfig()
            let uninstaller = AppUninstaller(
                config: config, scanner: scanner(config), history: environment.history, trash: environment.trash,
                isRunning: environment.isRunning, agents: environment.agents)
            let task = Task.detached { try uninstaller.review(choices) }
            stopScan = { task.cancel() }
            let review = try await task.value
            guard run == generation else { return }
            self.uninstaller = uninstaller
            asking = choices
            phase = .confirming(review)
        } catch {
            guard run == generation else { return }
            phase = before
            errorMessage = message(for: error)
        }
    }

    /// The only path to `AppUninstaller.apply`: from the confirmation on screen.
    public func confirm() async {
        guard case .confirming(let review) = phase, review.count > 0, let uninstaller else { return }
        guard !isBlocked() else {
            cancel()
            errorMessage = FileMoveModel.blockedMessage
            return
        }
        // A folder protected while the question was on screen must count.
        do {
            guard try environment.applyConfig() == uninstaller.config else {
                cancel()
                errorMessage = "A configuração mudou desde a conferência. Nada foi movido: confira de novo."
                return
            }
        } catch {
            cancel()
            errorMessage = message(for: error)
            return
        }
        asked = asking
        let run = start(.moving(review))
        self.uninstaller = nil
        isStopping = false
        let report = reporter(run)
        let task = Task.detached { uninstaller.apply(review, progress: report) }
        moving = task
        defer { moving = nil }
        let results = await task.value
        errorMessage = results.failure
        found = nil
        chosen = []
        flipped = []
        phase = .done(review, results, stoppedEarly: results.failure != nil || results.rows.count < review.count)
        onMoved(Set(results.rows.filter(\.outcome.didRemove).map(\.path)))
    }

    /// Leaves the items not reached yet as they are. The one being moved finishes first.
    public func stop() {
        guard isMoving else { return }
        isStopping = true
        moving?.cancel()
    }

    /// What was chosen and is still in its place, and why.
    static func kept(_ review: UninstallReview, _ results: UninstallResults) -> [(path: String, reason: String)] {
        let reached = Set(results.rows.map(\.path))
        let all = review.items.flatMap { ($0.isGone ? [] : [$0.app.path]) + $0.leftovers.map(\.path) }
        return review.refused.map { ($0.path, $0.reason) }
            + results.rows.compactMap { row in
                switch row.outcome {
                case .deleted, .trashed: nil
                case .refused(let reason): (row.path, reason)
                case .failed(let reason): (row.path, "Não foi movido: " + reason)
                case .partial(let reason): (row.path, "Confira: " + reason)
                }
            }
            + all.filter { !reached.contains($0) }.map { ($0, "Não processado: parou antes.") }
    }

    /// Homebrew goes on counting with these: the command that puts it right.
    static func homebrewCommand(_ review: UninstallReview, _ results: UninstallResults) -> String? {
        let gone = Set(results.rows.filter { $0.isApp && $0.outcome.didRemove }.map(\.path))
        let casks = Set(
            review.items.filter { item in
                // It would also take the other apps of the same package.
                (item.isGone || gone.contains(item.app.path)) && !item.app.caskPeers.contains(where: exists)
            }.compactMap(\.app.cask)
        ).sorted()
        return casks.isEmpty ? nil : "brew uninstall --cask --force " + casks.joined(separator: " ")
    }

    /// Leftovers of apps that did leave: something was writing to them, or it was stopped.
    var pending: [UninstallChoice] {
        guard case .done = phase else { return [] }
        return asked.compactMap { choice in
            // Whatever kept it here, when checking or when moving.
            let left = choice.leftovers.filter(Self.exists)
            return left.isEmpty || Self.exists(choice.app.path) ? nil : UninstallChoice(app: choice.app, leftovers: left)
        }
    }

    /// Checks them again, and asks again.
    func reviewPending() async { await review(pending, from: phase) }

    /// Gives up what has not acted yet.
    public func cancel() {
        switch phase {
        case .scanning:
            stopScan?()
            _ = start(.idle)
        case .checking, .confirming:
            stopScan?()
            _ = start(before)
        case .idle, .results, .moving, .done:
            break
        }
        uninstaller = nil
    }

    /// Forgets the results, after the configuration changed.
    public func reset() {
        guard !isMoving else { return }
        stopScan?()
        _ = start(.idle)
        uninstaller = nil
        found = nil
        chosen = []
        flipped = []
        open = []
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
