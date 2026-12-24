import Foundation

/// A folder that passed every check and waits for confirmation.
public struct ApplyItem: Sendable, Equatable {
    /// As the scan made just now sees it, never as the saved plan says.
    public var candidate: Candidate
    /// `.delete` or `.trash`.
    public var action: ActionKind
    fileprivate var requiresGitIgnored: Bool
}

public struct Refusal: Sendable, Equatable {
    public var path: String
    /// In Portuguese.
    public var reason: String
}

public struct Review: Sendable, Equatable {
    public var plan: Plan
    public var items: [ApplyItem]
    public var refused: [Refusal]
}

public struct ApplyResult: Sendable, Equatable {
    public enum Outcome: Sendable, Equatable {
        case deleted
        case trashed(String?)
        /// Nothing was touched.
        case refused(String)
        case failed(String)
        /// Failed after removing part of the content.
        case partial(String)
    }

    public var item: ApplyItem
    public var outcome: Outcome
}

public enum ApplyError: Error, Equatable, Sendable, LocalizedError {
    case planFromTheFuture
    /// `done` is what had already been acted on when the history stopped working.
    case historyUnavailable(String, done: [ApplyResult])

    public var errorDescription: String? {
        switch self {
        case .planFromTheFuture:
            "O plano tem uma data no futuro. Rode `faxina scan` de novo."
        case .historyUnavailable(let detail, _):
            "Não foi possível gravar o histórico, então nada mais foi removido: \(detail)"
        }
    }
}

/// The only part of Faxina that changes the disk.
///
/// A saved plan is a file anyone can edit, so it is only used to *narrow down*:
/// a folder is acted on when the plan lists it **and** a scan made right now,
/// with the configuration in effect, proposes it too.
public struct Applier: Sendable {
    public let config: Config

    private let history: HistoryStore
    private let remover: Remover
    private let inUse: InUseGuard

    /// `config.roots` and `config.protectedPaths` must be absolute and validated.
    public init(
        config: Config, history: HistoryStore = HistoryStore(), remover: Remover = Remover(),
        inUse: InUseGuard = InUseGuard()
    ) {
        self.config = config
        self.history = history
        self.remover = remover
        self.inUse = inUse
    }

    /// Read only. Says what `apply` would do.
    public func review(
        _ plan: Plan, now: Date = Date(), progress: (@Sendable (String) -> Void)? = nil
    ) async throws -> Review {
        // It would make "nothing changed since the scan" accept anything.
        guard plan.createdAt <= now else { throw ApplyError.planFromTheFuture }

        let fresh = try await DependencyScanner(config: config).scan(now: now, progress: progress)
        let proposed = Dictionary(fresh.candidates.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let skipped = Dictionary(fresh.skipped.map { ($0.path, $0.reason) }, uniquingKeysWith: { first, _ in first })
        let processes = Result { try inUse.snapshot() }

        var items: [ApplyItem] = []
        var refused: [Refusal] = []
        var seen = Set<String>()
        for planned in plan.candidates where seen.insert(planned.path).inserted {
            func refuse(_ reason: String) { refused.append(Refusal(path: planned.path, reason: reason)) }

            guard let current = proposed[planned.path], current.ruleID == planned.ruleID,
                let rule = config.rules.first(where: { $0.id == current.ruleID })
            else {
                refuse(
                    skipped[planned.path]
                        ?? "O scan de agora não propõe esta pasta: ela já não existe, está fora das raízes ou não bate mais com a regra."
                )
                continue
            }
            guard current.identity == planned.identity else {
                refuse("A pasta mudou desde o scan.")
                continue
            }
            guard let action = Self.action(planned: planned, current: current) else {
                refuse("Esta ação ainda não é suportada.")
                continue
            }
            do {
                try remover.inspect(
                    current.path, expecting: planned.identity, changedAfter: plan.createdAt,
                    forDeletion: action == .delete)
                if let reason = Self.busy(try processes.get(), current) {
                    refuse(reason)
                    continue
                }
            } catch {
                refuse(Self.describe(error))
                continue
            }
            var candidate = current
            candidate.identity = planned.identity
            items.append(ApplyItem(candidate: candidate, action: action, requiresGitIgnored: rule.require.gitIgnored))
        }

        return Review(
            plan: plan,
            items: items.sorted {
                $0.candidate.realSize != $1.candidate.realSize
                    ? $0.candidate.realSize > $1.candidate.realSize : $0.candidate.path < $1.candidate.path
            },
            refused: refused)
    }

    /// Acts on a confirmed review. Time may have passed at the prompt, so
    /// everything is reviewed once more, scan included, and each folder is checked
    /// again right before it is removed. Only what was confirmed is touched, never
    /// more destructively than what was shown.
    /// Throws when it cannot go on; what was done until then is in the history.
    public func apply(
        _ confirmed: Review, progress: (@Sendable (String) -> Void)? = nil
    ) async throws -> [ApplyResult] {
        let latest = try await review(confirmed.plan, progress: progress)
        let stillThere = Dictionary(latest.items.map { ($0.candidate.path, $0) }, uniquingKeysWith: { first, _ in first })

        var results: [ApplyResult] = []
        for (index, shown) in confirmed.items.enumerated() {
            progress?("Removendo \(index + 1)/\(confirmed.items.count): \(shown.candidate.path)")
            guard var item = stillThere[shown.candidate.path], item.candidate.identity == shown.candidate.identity else {
                let reason = latest.refused.first { $0.path == shown.candidate.path }?.reason
                results.append(ApplyResult(item: shown, outcome: .refused(reason ?? "Mudou desde a confirmação.")))
                continue
            }
            if shown.action == .trash { item.action = .trash }
            do {
                results.append(ApplyResult(item: item, outcome: try act(on: item, plan: confirmed.plan)))
            } catch let failure as HistoryFailure {
                if let outcome = failure.outcome { results.append(ApplyResult(item: item, outcome: outcome)) }
                throw ApplyError.historyUnavailable(failure.detail, done: results)
            }
        }
        return results
    }

    private func act(on item: ApplyItem, plan: Plan) throws -> ApplyResult.Outcome {
        let candidate = item.candidate
        let url = URL(fileURLWithPath: candidate.path, isDirectory: false)
        var action = item.action

        do {
            try PathGuard(
                allowedRoots: config.roots.map { URL(fileURLWithPath: $0) },
                protectedPaths: config.protectedPaths.map { URL(fileURLWithPath: $0) }
            ).check(url)
        } catch {
            return .refused("A verificação de segurança do caminho falhou.")
        }

        switch GitGuard().status(of: url) {
        case .ignored:
            break
        case .notARepository:
            action = .trash
        case .notIgnored:
            if item.requiresGitIgnored { return .refused("A pasta não está mais ignorada pelo Git.") }
            action = .trash
        case .hasTrackedFiles:
            return .refused("A pasta contém arquivos versionados no Git.")
        case .isRepository, .containsRepository:
            return .refused("Há um repositório Git na pasta.")
        case .unknown(let message):
            return .refused("O Git não confirmou que é seguro remover: \(message)")
        }

        do {
            if let reason = Self.busy(try inUse.snapshot(), candidate) { return .refused(reason) }
            // Last, so that as little time as possible passes before acting.
            try remover.inspect(
                candidate.path, expecting: candidate.identity, changedAfter: plan.createdAt,
                forDeletion: action == .delete)
        } catch {
            return .refused(Self.describe(error))
        }

        var entry = HistoryEntry(
            date: Date(), operationID: UUID().uuidString, planID: plan.id, ruleID: candidate.ruleID,
            path: candidate.path, action: action, size: candidate.realSize, outcome: .started)
        try record(entry, after: nil)

        let outcome: ApplyResult.Outcome
        do {
            if action == .delete {
                try remover.delete(candidate.path, expecting: candidate.identity, changedAfter: plan.createdAt)
                entry.outcome = .deleted
                outcome = .deleted
            } else {
                let destination = try remover.moveToTrash(
                    candidate.path, expecting: candidate.identity, changedAfter: plan.createdAt)
                entry.outcome = .trashed
                entry.trashPath = destination?.path
                outcome = .trashed(destination?.path)
            }
        } catch {
            let message = Self.describe(error)
            if case RemoverError.failed(_, _, partial: true) = error {
                entry.outcome = .partial
                outcome = .partial(message)
            } else {
                entry.outcome = .failed
                outcome = .failed(message)
            }
            entry.detail = message
        }
        entry.date = Date()
        try record(entry, after: outcome)
        return outcome
    }

    private struct HistoryFailure: Error {
        var detail: String
        /// What had just happened to the folder, if anything had.
        var outcome: ApplyResult.Outcome?
    }

    private func record(_ entry: HistoryEntry, after outcome: ApplyResult.Outcome?) throws {
        do {
            try history.append(entry)
        } catch {
            throw HistoryFailure(detail: Self.describe(error), outcome: outcome)
        }
    }

    /// Deleting for good needs both the plan and the current scan to call it
    /// safe; everything else goes to the Trash.
    public static func action(planned: Candidate, current: Candidate) -> ActionKind? {
        let removals: Set<ActionKind> = [.delete, .trash]
        guard removals.contains(planned.action), removals.contains(current.action) else { return nil }
        let certain = planned.action == .delete && current.action == .delete
            && planned.risk == .low && current.risk == .low
        return certain ? .delete : .trash
    }

    private static func busy(_ processes: InUseSnapshot, _ candidate: Candidate) -> String? {
        let project = ProjectRelations().repository(of: candidate.projectPath) ?? candidate.projectPath
        guard let process = processes.users(of: candidate.path, project: project).first else {
            return nil
        }
        return "Em uso pelo processo \(process.command) (pid \(process.pid)). Feche-o e tente de novo."
    }

    private static func describe(_ error: any Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? SystemMessage.describe(error)
    }
}
