import Foundation

public struct CacheReview: Sendable, Equatable {
    public var items: [CacheItem]
    public var refused: [Refusal]

    public init(items: [CacheItem], refused: [Refusal]) {
        self.items = items
        self.refused = refused
    }
}

public struct CacheResult: Sendable, Equatable {
    public var item: CacheItem
    public var outcome: ApplyResult.Outcome

    public init(item: CacheItem, outcome: ApplyResult.Outcome) {
        self.item = item
        self.outcome = outcome
    }
}

/// Removes the caches that `CacheScanner` proposes, and nothing else: a folder is acted
/// on when it was confirmed **and** the scanner still proposes it.
public struct CacheCleaner: Sendable {
    public enum Failure: Error, Sendable, LocalizedError {
        /// `done` is what had already been acted on when the history stopped working.
        case historyUnavailable(String, done: [CacheResult])

        public var errorDescription: String? {
            switch self {
            case .historyUnavailable(let detail, _):
                "Não foi possível gravar o histórico, então nada mais foi removido: \(detail)"
            }
        }
    }

    public let config: Config

    private let scanner: CacheScanner
    private let history: HistoryStore
    private let remover: Remover
    private let inUse: InUseGuard
    /// Whether an app with this bundle identifier is open.
    private let isRunning: @Sendable (String) -> Bool
    /// Test hook: called after the history entry, right before the last check.
    private let willRemove: @Sendable () -> Void

    public init(
        config: Config, home: URL, applications: [URL], history: HistoryStore, remover: Remover = Remover(),
        inUse: InUseGuard = InUseGuard(), isRunning: @escaping @Sendable (String) -> Bool
    ) throws {
        self.init(
            config: config, scanner: try CacheScanner(config: config, home: home, applications: applications),
            history: history, remover: remover, inUse: inUse, isRunning: isRunning, willRemove: {})
    }

    init(
        config: Config, scanner: CacheScanner, history: HistoryStore, remover: Remover, inUse: InUseGuard,
        isRunning: @escaping @Sendable (String) -> Bool, willRemove: @escaping @Sendable () -> Void
    ) {
        self.config = config
        self.scanner = scanner
        self.history = history
        self.remover = remover
        self.inUse = inUse
        self.isRunning = isRunning
        self.willRemove = willRemove
    }

    /// Read only. Says what `apply` would do.
    public func review(_ items: [CacheItem]) throws -> CacheReview {
        let entries = try proposed()
        let processes = try inUse.snapshot()
        var review = CacheReview(items: [], refused: [])
        var seen = Set<String>()
        for item in items where seen.insert(item.path).inserted {
            if let reason = refusal(item, entries[item.path], processes) {
                review.refused.append(Refusal(path: item.path, reason: reason))
            } else {
                review.items.append(item)
            }
        }
        return review
    }

    /// Acts on a confirmed review, checking each folder again right before removing it.
    /// When the task is cancelled it stops between two folders, and the ones not reached
    /// have no result.
    public func apply(
        _ confirmed: CacheReview, progress: (@Sendable (String) -> Void)? = nil
    ) throws -> [CacheResult] {
        let entries = try proposed()
        var results: [CacheResult] = []
        for (index, item) in confirmed.items.enumerated() {
            if Task.isCancelled { break }
            progress?("Removendo \(index + 1)/\(confirmed.items.count): \(item.name)")
            do {
                results.append(CacheResult(item: item, outcome: try remove(item, entries[item.path])))
            } catch let failure as HistoryFailure {
                if let outcome = failure.outcome { results.append(CacheResult(item: item, outcome: outcome)) }
                throw Failure.historyUnavailable(failure.detail, done: results)
            }
        }
        return results
    }

    private func proposed() throws -> [String: CacheEntry] {
        Dictionary(try scanner.entries().map { (scanner.path(of: $0), $0) }, uniquingKeysWith: { first, _ in first })
    }

    private func remove(_ item: CacheItem, _ entry: CacheEntry?) throws -> ApplyResult.Outcome {
        do {
            if let reason = refusal(item, entry, try inUse.snapshot()) { return .refused(reason) }
        } catch {
            return .refused(Self.describe(error))
        }

        var record = HistoryEntry(
            date: Date(), operationID: UUID().uuidString, planID: "caches", ruleID: item.ruleID, path: item.path,
            action: item.action, size: item.size, outcome: .started)
        try write(record, after: nil)

        // Writing the history takes time, enough for the app to be opened.
        willRemove()
        if let reason = open(item) {
            record.date = Date()
            record.outcome = .failed
            record.detail = reason
            try write(record, after: .refused(reason))
            return .refused(reason)
        }

        let outcome: ApplyResult.Outcome
        do {
            if item.action == .delete {
                try remover.delete(item.path, expecting: item.identity, changedAfter: item.seenAt)
                record.outcome = .deleted
                outcome = .deleted
            } else {
                let destination = try remover.moveToTrash(
                    item.path, expecting: item.identity, changedAfter: item.seenAt)
                record.outcome = .trashed
                record.trashPath = destination?.path
                outcome = .trashed(destination?.path)
            }
        } catch {
            let message = Self.describe(error)
            if case RemoverError.failed(_, _, partial: true) = error {
                record.outcome = .partial
                outcome = .partial(message)
            } else {
                record.outcome = .failed
                outcome = .failed(message)
            }
            record.detail = message
        }
        record.date = Date()
        try write(record, after: outcome)
        return outcome
    }

    private func refusal(_ item: CacheItem, _ entry: CacheEntry?, _ processes: InUseSnapshot) -> String? {
        guard let entry, entry.ruleID == item.ruleID, entry.bundleIDs == item.bundleIDs else {
            return "A Faxina não propõe mais esta pasta."
        }
        // Never more destructively than the rule in effect.
        guard item.action == .trash || (item.action == .delete && entry.action == .delete) else {
            return "Esta pasta só pode ir para a Lixeira."
        }
        if let reason = scanner.reason(entry) { return "Fica como está: \(reason)." }
        if let reason = open(item) { return reason }
        if let process = processes.users(of: item.path, project: item.path).first { return process.refusal }
        do {
            try remover.inspect(
                item.path, expecting: item.identity, changedAfter: item.seenAt, forDeletion: item.action == .delete)
        } catch {
            return Self.describe(error)
        }
        return nil
    }

    private func open(_ item: CacheItem) -> String? {
        item.bundleIDs.contains(where: isRunning) ? "O app está aberto. Feche-o e tente de novo." : nil
    }

    private struct HistoryFailure: Error {
        var detail: String
        /// What had just happened to the folder, if anything had.
        var outcome: ApplyResult.Outcome?
    }

    private func write(_ entry: HistoryEntry, after outcome: ApplyResult.Outcome?) throws {
        do {
            try history.append(entry)
        } catch {
            throw HistoryFailure(detail: Self.describe(error), outcome: outcome)
        }
    }

    private static func describe(_ error: any Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? SystemMessage.describe(error)
    }
}
