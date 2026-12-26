import Foundation

/// What the person chose of one app.
public struct UninstallChoice: Sendable, Equatable {
    public var app: AppEntry
    /// Paths of the chosen leftovers.
    public var leftovers: Set<String>

    public init(app: AppEntry, leftovers: Set<String>) {
        self.app = app
        self.leftovers = leftovers
    }
}

/// What will be moved, measured again. Of each app, only the chosen leftovers.
public struct UninstallReview: Sendable, Equatable {
    public var items: [AppItem]
    public var refused: [Refusal]

    public init(items: [AppItem], refused: [Refusal]) {
        self.items = items
        self.refused = refused
    }

    /// Apps and leftovers.
    public var count: Int { items.reduce(0) { $0 + $1.leftovers.count + ($1.isGone ? 0 : 1) } }
    public var size: Int64 { items.reduce(0) { $0 + $1.size + $1.leftovers.reduce(0) { $0 + $1.size } } }
}

public struct UninstallRow: Sendable, Equatable {
    /// Path of the app it is about.
    public var app: String
    public var path: String
    public var size: Int64
    public var outcome: ApplyResult.Outcome
    public var isApp: Bool { app == path }
}

public struct UninstallResults: Sendable, Equatable {
    public var rows: [UninstallRow] = []
    /// Why it stopped before the end.
    public var failure: String?
    /// What the person has to know besides what happened to each item.
    public var notes: [String] = []
}

/// Moves apps and what they left to the Trash, and can do nothing else.
///
/// The app goes first. What it left only goes when the app is no longer there, and only
/// what `AppScanner` still proposes at that moment.
public struct AppUninstaller: Sendable {
    public let config: Config
    private let scanner: AppScanner
    private let history: HistoryStore
    private let remover: Remover
    private let inUse: InUseGuard
    private let isRunning: @Sendable (String) -> Bool
    private let agents: LaunchControl
    /// How long what an agent ran may take to end.
    private let patience: Duration
    /// Test hook: called after the history entry, right before the last check.
    private let willMove: @Sendable (String) -> Void

    public static let planID = "aplicativos"

    public init(
        config: Config, scanner: AppScanner, history: HistoryStore, trash: @escaping Remover.Trash = Remover.systemTrash,
        inUse: InUseGuard = InUseGuard(), isRunning: @escaping @Sendable (String) -> Bool, agents: LaunchControl
    ) {
        self.init(
            config: config, scanner: scanner, history: history, trash: trash, inUse: inUse, isRunning: isRunning,
            agents: agents, patience: .seconds(5), willMove: { _ in })
    }

    init(
        config: Config, scanner: AppScanner, history: HistoryStore, trash: @escaping Remover.Trash,
        inUse: InUseGuard, isRunning: @escaping @Sendable (String) -> Bool, agents: LaunchControl, patience: Duration,
        willMove: @escaping @Sendable (String) -> Void
    ) {
        self.config = config
        self.scanner = scanner
        self.history = history
        remover = Remover(trash: trash)
        self.inUse = inUse
        self.isRunning = isRunning
        self.agents = agents
        self.patience = patience
        self.willMove = willMove
    }

    // MARK: - Review

    /// Read only. Measures everything again and says what `apply` would do.
    public func review(_ choices: [UninstallChoice]) throws -> UninstallReview {
        let processes = try inUse.snapshot()
        var review = UninstallReview(items: [], refused: [])
        var seen = Set<String>()
        for choice in choices where seen.insert(choice.app.path).inserted {
            try Task.checkCancellation()
            func refuse(_ path: String, _ reason: String) { review.refused.append(Refusal(path: path, reason: reason)) }
            guard var item = try scanner.refresh(choice.app) else {
                refuse(choice.app.path, "O app não está mais ali, ou há outra cópia dele. Verifique de novo.")
                continue
            }
            let found = Set(item.leftovers.map(\.path))
            item.leftovers.removeAll { !choice.leftovers.contains($0.path) }
            if !item.isGone, let reason = refusal(item, item.leftovers.contains { $0.kind == .agent } ? nil : processes) {
                refuse(choice.app.path, reason)
                continue
            }
            for path in choice.leftovers.subtracting(found).sorted() {
                refuse(path, "A Faxina não propõe mais este item.")
            }
            // An agent of the app may have them open, and it stops first.
            let stopsFirst = item.leftovers.contains { $0.kind == .agent }
            for leftover in item.leftovers {
                guard let reason = refusal(leftover, stopsFirst ? nil : processes) else { continue }
                refuse(leftover.path, reason)
                item.leftovers.removeAll { $0.path == leftover.path }
            }
            if !item.isGone || !item.leftovers.isEmpty { review.items.append(item) }
        }
        return review
    }

    /// `processes` is `nil` when agents of the app have to stop first.
    private func refusal(_ item: AppItem, _ processes: InUseSnapshot?) -> String? {
        if let reason = scanner.reason(item.app) { return "Fica como está: \(reason)." }
        if item.app.ids.contains(where: isRunning) { return "O app está aberto. Feche-o e tente de novo." }
        if let process = processes?.users(of: item.app.path, project: item.app.path).first { return process.refusal }
        guard let identity = item.identity else { return "O app não está mais ali." }
        do {
            try remover.inspect(item.app.path, expecting: identity, changedAfter: item.seenAt)
        } catch {
            return Self.describe(error)
        }
        return nil
    }

    private func refusal(_ item: Leftover, _ processes: InUseSnapshot?) -> String? {
        if let reason = scanner.reason(leftover: item.path, isFolder: item.isFolder) { return "Fica como está: \(reason)." }
        if let process = processes?.users(of: item.path, project: item.path).first { return process.refusal }
        guard item.isFolder else {
            return (try? PathGuard.identity(of: URL(fileURLWithPath: item.path))) == item.identity
                ? nil : "Mudou desde a conferência."
        }
        do {
            try remover.inspect(item.path, expecting: item.identity, changedAfter: item.seenAt)
        } catch {
            return Self.describe(error)
        }
        return nil
    }

    // MARK: - Apply

    /// Acts on a confirmed review, checking each item again right before moving it. When
    /// the task is cancelled it stops between two items, and the ones not reached have no
    /// result.
    public func apply(_ confirmed: UninstallReview, progress: (@Sendable (String) -> Void)? = nil) -> UninstallResults {
        var results = UninstallResults()
        do {
            for item in confirmed.items {
                if Task.isCancelled { break }
                try uninstall(item, &results, progress)
            }
        } catch is CancellationError {
            // Stopped by the person: what was not reached has no result.
        } catch let failure as HistoryFailure {
            results.failure = "Não foi possível gravar o histórico, então nada mais foi movido: \(failure.detail)"
        } catch {
            results.failure = Self.describe(error)
        }
        return results
    }

    private static let isOpen = "O app está aberto. Feche-o e tente de novo."
    private static let changed = "O app mudou desde a conferência. Verifique de novo."

    private func uninstall(
        _ item: AppItem, _ results: inout UninstallResults, _ progress: (@Sendable (String) -> Void)?
    ) throws {
        func add(_ path: String, _ size: Int64, _ outcome: ApplyResult.Outcome) {
            results.rows.append(UninstallRow(app: item.app.path, path: path, size: size, outcome: outcome))
        }
        func keepLeftovers(_ reason: String) {
            for leftover in item.leftovers { add(leftover.path, leftover.size, .refused(reason)) }
        }
        progress?(item.app.name)
        var leftovers = item.leftovers
        var stopped: [Stopped] = []
        defer { restart(stopped, of: item, &results) }
        if item.isGone {
            // First, or what they have open would be refused. Each one is asked again later.
            if let now = try scanner.refresh(item.app, measures: false), now.isGone {
                _ = try stopAgents(item, now, &leftovers, &stopped)
            }
        } else {
            let refusal = try prepare(item, &leftovers, &stopped)
            let outcome: ApplyResult.Outcome =
                if let refusal { .refused(refusal) } else {
                    try move(item.app.path, item.size, isFolder: true, rule: "app", item.identity, item.seenAt, in: &results, item) {
                        do { return self.refusal(item, try inUse.snapshot()) } catch { return Self.describe(error) }
                    }
                }
            add(item.app.path, item.size, outcome)
            guard case .trashed = outcome else { return keepLeftovers("O app não saiu, então isto fica.") }
        }

        // Asking takes a third of a second: for what it left, an answer counts for a moment.
        var asked: (processes: InUseSnapshot, proposed: [String: Leftover], at: ContinuousClock.Instant)?
        /// `nil` when the app is there again: an update may have put it back.
        func ask() throws -> (processes: InUseSnapshot, proposed: [String: Leftover])? {
            guard case .failure(let error) = SafetyFS.lstat(item.app.path), error.isMissing else { return nil }
            if let asked, ContinuousClock.now - asked.at < .seconds(2) { return (asked.processes, asked.proposed) }
            let now = ContinuousClock.now
            let fresh = try scanner.refresh(item.app, measures: false)
            guard fresh?.isGone != false else { return nil }
            let proposed = Dictionary((fresh?.leftovers ?? []).map { ($0.path, $0) }) { first, _ in first }
            let processes = try inUse.snapshot()
            asked = (processes, proposed, now)
            return (processes, proposed)
        }
        for leftover in leftovers {
            if Task.isCancelled { return }
            progress?(leftover.path)
            var cancelled = false
            let outcome = try move(
                leftover.path, leftover.size, isFolder: leftover.isFolder, rule: "sobra-" + leftover.kind.rawValue,
                leftover.identity, leftover.seenAt, in: &results, item
            ) {
                do {
                    guard let now = try ask() else { return "O app está instalado de novo, então isto fica." }
                    guard let proposed = now.proposed[leftover.path], proposed.kind == leftover.kind else {
                        return "A Faxina não propõe mais este item."
                    }
                    if item.app.ids.contains(where: isRunning) { return Self.isOpen }
                    if leftover.kind == .agent {
                        // Its label is the one that was asked about just now.
                        guard proposed.identity == leftover.identity, let label = proposed.label else { return Self.changed }
                        if item.isGone, try agents.stop(label, leftover.path) { stopped.append(Stopped(agent: proposed, isSure: true)) }
                    }
                    return refusal(leftover, now.processes)
                } catch is CancellationError {
                    cancelled = true
                    return ""
                } catch {
                    return Self.describe(error)
                }
            }
            if cancelled { return }
            add(leftover.path, leftover.size, outcome)
        }
    }

    private struct Stopped {
        var agent: Leftover
        /// Otherwise the request failed, and it may have stopped all the same.
        var isSure: Bool
    }

    /// Looks at the app again, and stops its agents. Says why it must stay, or `nil`.
    private func prepare(_ item: AppItem, _ leftovers: inout [Leftover], _ stopped: inout [Stopped]) throws -> String? {
        if item.app.ids.contains(where: isRunning) { return Self.isOpen }
        guard let now = try scanner.refresh(item.app, measures: false), now.identity == item.identity else { return Self.changed }
        if let reason = scanner.reason(now.app) { return "Fica como está: \(reason)." }
        return try stopAgents(item, now, &leftovers, &stopped)
    }

    /// Kinds that only the app writes. The rest may have work of the person, saved while the
    /// question was on screen: with a change, it stays, and the person is asked again.
    private static let refreshable: Set<Leftover.Kind> = [.preferences, .cache, .web, .logs, .state]

    /// Says why one did not stop, or `nil`.
    ///
    /// - Parameters:
    ///   - leftovers: what the agents wrote until they ended is taken into account.
    ///   - stopped: the ones to start again if the app stays, even when stopping failed.
    private func stopAgents(
        _ item: AppItem, _ now: AppItem, _ leftovers: inout [Leftover], _ stopped: inout [Stopped]
    ) throws -> String? {
        let chosen = item.leftovers.filter { $0.kind == .agent }
        guard !chosen.isEmpty else { return nil }
        for agent in chosen {
            guard let fresh = now.leftovers.first(where: { $0.path == agent.path }), fresh.kind == .agent,
                fresh.identity == agent.identity, let label = fresh.label
            else { return Self.changed }
            do {
                if try agents.stop(label, agent.path) { stopped.append(Stopped(agent: fresh, isSure: true)) }
            } catch {
                stopped.append(Stopped(agent: fresh, isSure: false))
                return "Um agente dele não parou: \(Self.describe(error))."
            }
        }
        guard !stopped.isEmpty else { return nil }
        waitForEnd(of: item.app.path)
        let after = try scanner.refresh(item.app, measures: false)?.leftovers ?? []
        for index in leftovers.indices where Self.refreshable.contains(leftovers[index].kind) {
            let seen = leftovers[index]
            // Another folder in the same place does not count. A file of preferences is
            // another one each time that macOS writes it.
            guard let fresh = after.first(where: { $0.path == seen.path }), fresh.kind == seen.kind, fresh.isFolder == seen.isFolder,
                fresh.identity.device == seen.identity.device,
                fresh.identity.inode == seen.identity.inode || seen.kind == .preferences && !seen.isFolder
            else { continue }
            leftovers[index].identity = fresh.identity
            leftovers[index].seenAt = fresh.seenAt
        }
        return nil
    }

    /// With an app in its place, this one or the one that an update put there, it goes on
    /// working as before. What counts is what is on the disk, not how the uninstall ended.
    private func restart(_ stopped: [Stopped], of item: AppItem, _ results: inout UninstallResults) {
        guard !stopped.isEmpty, case .success(let info) = SafetyFS.lstat(item.app.path), info.isDirectory else { return }
        for one in stopped {
            // Its file may have gone to the Trash, or be another by now.
            guard let label = one.agent.label, let job = LaunchControl.Job(contentsOf: one.agent.path), job.label == label,
                job.isInside(item.app.path)
            else { continue }
            let hasStarted = (try? agents.start(label, one.agent.path)) != nil
            if !hasStarted || !one.isSure {
                results.notes.append(
                    "O agente \(label) pode ter ficado parado. Se ele estava ligado, volta quando você entrar de novo no Mac.")
            }
        }
    }

    private func waitForEnd(of app: String) {
        let limit = ContinuousClock.now + patience
        while ContinuousClock.now < limit, !Task.isCancelled {
            if let processes = try? inUse.snapshot(), processes.users(of: app, project: app).isEmpty { return }
            Thread.sleep(forTimeInterval: 0.2)
        }
    }

    private struct HistoryFailure: Error { var detail: String }

    /// Written down before and after. `check` is asked twice: before writing, and again
    /// right before moving, since writing takes time.
    private func move(
        _ path: String, _ size: Int64, isFolder: Bool, rule: String, _ identity: FileIdentity?, _ seenAt: Date,
        in results: inout UninstallResults, _ item: AppItem, check: () -> String?
    ) throws -> ApplyResult.Outcome {
        guard let identity else { return .refused("Não está mais ali.") }
        if let reason = check() { return .refused(reason) }
        var entry = HistoryEntry(
            date: Date(), operationID: UUID().uuidString, planID: Self.planID, ruleID: rule, path: path, action: .trash,
            size: size, outcome: .started, detail: path == item.app.path ? nil : "de \(item.app.name)")
        func write(after outcome: ApplyResult.Outcome?) throws {
            do {
                try history.append(entry)
            } catch {
                if let outcome {
                    results.rows.append(UninstallRow(app: item.app.path, path: path, size: size, outcome: outcome))
                }
                throw HistoryFailure(detail: Self.describe(error))
            }
        }
        try write(after: nil)
        willMove(path)

        let outcome: ApplyResult.Outcome
        if item.app.ids.contains(where: isRunning) {
            outcome = .refused("O app foi aberto agora. Feche-o e tente de novo.")
        } else {
            do {
                let destination = isFolder
                    ? try remover.moveToTrash(path, expecting: identity, changedAfter: seenAt)
                    : try remover.moveFileToTrash(path, expecting: identity)
                entry.trashPath = destination?.path
                outcome = .trashed(destination?.path)
            } catch RemoverError.failed(let path, let detail, partial: true) {
                outcome = .partial("\(detail) (\(path))")
            } catch {
                outcome = .failed(Self.describe(error))
            }
        }
        switch outcome {
        case .trashed: entry.outcome = .trashed
        case .partial(let detail):
            entry.outcome = .partial
            entry.detail = detail
        case .refused(let detail), .failed(let detail):
            entry.outcome = .failed
            entry.detail = detail
        case .deleted: break
        }
        entry.date = Date()
        try write(after: outcome)
        return outcome
    }

    private static func describe(_ error: any Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? SystemMessage.describe(error)
    }
}
