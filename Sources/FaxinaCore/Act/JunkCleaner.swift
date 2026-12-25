import Foundation

public struct JunkReview: Sendable, Equatable {
    public var caches: CacheReview
    public var logs: FileReview
    public var installers: FileReview

    public var count: Int { caches.items.count + logs.items.count + installers.items.count }
    public var refused: [Refusal] { caches.refused + logs.refused + installers.refused }
}

public struct JunkResults: Sendable, Equatable {
    public var caches: [CacheResult] = []
    public var logs: [FileResult] = []
    public var installers: [FileResult] = []
    /// Why it stopped before the end, when something failed.
    public var failure: String?

    public var count: Int { caches.count + logs.count + installers.count }
}

/// Removes what `JunkScanner` found. Only caches can be deleted for good, and only by
/// `CacheCleaner`; logs and installers go through `FileTrasher`, which cannot.
public struct JunkCleaner: Sendable {
    public let config: Config

    private let caches: CacheCleaner
    private let logs: FileTrasher
    private let installers: FileTrasher?

    public init(
        config: Config, home: URL, applications: [URL], history: HistoryStore, trash: @escaping Remover.Trash,
        isRunning: @escaping @Sendable (String) -> Bool
    ) throws {
        self.config = config
        caches = try CacheCleaner(
            config: config, home: home, applications: applications, history: history, remover: Remover(trash: trash),
            isRunning: isRunning)
        logs = FileTrasher(config: config, purpose: .logs, history: history, trash: trash, home: home)
        installers = (try? InstallerScanner.scope(config, home: home)).map {
            FileTrasher(config: $0, purpose: .installers, history: history, trash: trash, home: home)
        }
    }

    /// Read only. Says what `apply` would do.
    public func review(caches: [CacheItem], logs: [FoundFile], installers: [FoundFile]) throws -> JunkReview {
        let nothing = FileReview(items: [], refused: [])
        return JunkReview(
            caches: caches.isEmpty ? CacheReview(items: [], refused: []) : try self.caches.review(caches),
            logs: logs.isEmpty ? nothing : try self.logs.review(logs),
            installers: installers.isEmpty
                ? nothing
                : try self.installers?.review(installers)
                    ?? FileReview(
                        items: [],
                        refused: installers.map { Refusal(path: $0.path, reason: "A pasta Downloads não pode ser mexida.") }))
    }

    /// Acts on a confirmed review: caches, logs and then installers. Stops between two
    /// items when the task is cancelled, and at the first failure of the history. The
    /// ones not reached have no result.
    public func apply(_ confirmed: JunkReview, progress: (@Sendable (String) -> Void)? = nil) -> JunkResults {
        var results = JunkResults()
        do {
            if !confirmed.caches.items.isEmpty {
                results.caches = try caches.apply(confirmed.caches, progress: progress)
            }
        } catch {
            if case CacheCleaner.Failure.historyUnavailable(_, let done) = error { results.caches = done }
            results.failure = Self.describe(error)
            return results
        }
        (results.logs, results.failure) = Self.move(confirmed.logs, with: logs, progress)
        guard results.failure == nil, let installers else { return results }
        (results.installers, results.failure) = Self.move(confirmed.installers, with: installers, progress)
        return results
    }

    private static func move(
        _ review: FileReview, with trasher: FileTrasher, _ progress: (@Sendable (String) -> Void)?
    ) -> ([FileResult], failure: String?) {
        do {
            return (try trasher.apply(review, progress: progress), nil)
        } catch {
            var done: [FileResult] = []
            if case FileTrasher.Failure.historyUnavailable(_, let results) = error { done = results }
            return (done, describe(error))
        }
    }

    private static func describe(_ error: any Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? SystemMessage.describe(error)
    }
}
