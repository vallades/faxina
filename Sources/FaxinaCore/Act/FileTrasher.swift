import Darwin
import Foundation

public struct FileReview: Sendable, Equatable {
    public var items: [FoundFile]
    public var refused: [Refusal]
    /// For duplicates, by the path of each item: the copy that stays. The item only
    /// moves while that copy is there with the same content.
    public var keepers: [String: FoundFile] = [:]
}

public struct FileResult: Sendable, Equatable {
    public var file: FoundFile
    /// `.trashed`, `.refused`, `.failed` or `.partial`. Never `.deleted`.
    public var outcome: ApplyResult.Outcome
}

/// Moves personal files to the Trash, and can do nothing else: what cannot be
/// recreated is never deleted for good.
public struct FileTrasher: Sendable {
    public enum Failure: Error, Sendable, LocalizedError {
        /// `done` is what had already been acted on when the history stopped working.
        case historyUnavailable(String, done: [FileResult])

        public var errorDescription: String? {
            switch self {
            case .historyUnavailable(let detail, _):
                "Não foi possível gravar o histórico, então nada mais foi movido: \(detail)"
            }
        }
    }

    /// Which files, and so where it may act.
    enum Purpose: Sendable {
        /// In `config.fileRoots`.
        case personal
        /// The same, and only installers.
        case installers
        /// Old logs in `~/Library/Logs`, whatever `config.fileRoots` says.
        case logs
    }

    public let config: Config

    private let purpose: Purpose
    private let history: HistoryStore
    private let trash: Remover.Trash
    private let inUse: InUseGuard
    private let home: URL
    /// Test hooks: called after comparing two copies, and after the history entry,
    /// right before the last check.
    private let didCompare: @Sendable () -> Void
    private let willMove: @Sendable () -> Void

    /// `config.fileRoots` and `config.protectedPaths` must be absolute.
    public init(
        config: Config, history: HistoryStore = HistoryStore(), trash: @escaping Remover.Trash = Remover.systemTrash,
        inUse: InUseGuard = InUseGuard(), home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        self.init(config: config, purpose: .personal, history: history, trash: trash, inUse: inUse, home: home)
    }

    init(
        config: Config, purpose: Purpose = .personal, history: HistoryStore, trash: @escaping Remover.Trash,
        inUse: InUseGuard = InUseGuard(), home: URL,
        didCompare: @escaping @Sendable () -> Void = {}, willMove: @escaping @Sendable () -> Void = {}
    ) {
        self.config = config
        self.purpose = purpose
        self.history = history
        self.trash = trash
        self.inUse = inUse
        self.home = home
        self.didCompare = didCompare
        self.willMove = willMove
    }

    /// Read only. Says what `apply` would do.
    public func review(_ files: [FoundFile]) throws -> FileReview {
        try review(files, keepers: [:])
    }

    /// The same for copies. The contents are only compared by `apply`.
    public func review(_ choices: [DuplicateChoice]) throws -> FileReview {
        var keepers: [String: FoundFile] = [:]
        for choice in choices {
            for file in choice.remove { keepers[file.path] = choice.keep }
        }
        return try review(choices.flatMap(\.remove), keepers: keepers)
    }

    private func review(_ files: [FoundFile], keepers: [String: FoundFile]) throws -> FileReview {
        let processes = try inUse.snapshot()
        let leaving = Set(files.map(\.identity))
        var review = FileReview(items: [], refused: [], keepers: keepers)
        var seen = Set<String>()
        for file in files where seen.insert(file.path).inserted {
            if let reason = refusal(file, processes: processes)
                ?? keepers[file.path].flatMap({ refusal(keeper: $0, leaving: leaving) })
            {
                review.refused.append(Refusal(path: file.path, reason: reason))
            } else {
                review.items.append(file)
            }
        }
        return review
    }

    /// Acts on a confirmed review. Every file is checked again right before it is
    /// moved, and only what was confirmed is touched. When the task is cancelled it
    /// stops between two files, and the ones not reached have no result.
    public func apply(
        _ confirmed: FileReview, progress: (@Sendable (String) -> Void)? = nil
    ) throws -> [FileResult] {
        var results: [FileResult] = []
        let leaving = Set(confirmed.items.map(\.identity))
        let openFiles = OpenFiles(inUse, reuse: purpose == .logs ? .seconds(2) : .zero)
        for (index, file) in confirmed.items.enumerated() {
            if Task.isCancelled { break }
            progress?("Movendo \(index + 1)/\(confirmed.items.count): \(file.path)")
            do {
                results.append(FileResult(file: file, outcome: try move(
                    file, keeper: confirmed.keepers[file.path], leaving: leaving, openFiles)))
            } catch is CancellationError {
                break
            } catch let failure as HistoryFailure {
                if let outcome = failure.outcome { results.append(FileResult(file: file, outcome: outcome)) }
                throw Failure.historyUnavailable(failure.detail, done: results)
            }
        }
        return results
    }

    /// Throws `CancellationError` only before anything is written or moved.
    private func move(
        _ file: FoundFile, keeper: FoundFile?, leaving: Set<SafetyFS.ID>, _ openFiles: OpenFiles
    ) throws -> ApplyResult.Outcome {
        var compared: [timespec?] = []
        do {
            if let keeper {
                // Reading may take minutes, so what does not need it is asked before,
                // and everything is asked again after.
                if let reason = refusal(file, processes: nil) ?? refusal(keeper: keeper, leaving: leaving) {
                    return .refused(reason)
                }
                compared = [Self.changeTime(file), Self.changeTime(keeper)]
                guard try Remover.withoutDownloads({ try FileContent.isEqual(file, keeper) }) else {
                    return .refused("O conteúdo não é mais igual ao da cópia que fica.")
                }
                didCompare()
            }
            if let reason = refusal(file, processes: try openFiles.snapshot())
                ?? keeper.flatMap({ refusal(keeper: $0, leaving: leaving) })
            {
                return .refused(reason)
            }
        } catch let error as CancellationError {
            throw error
        } catch {
            return .refused(Self.describe(error))
        }

        var entry = HistoryEntry(
            date: Date(), operationID: UUID().uuidString, planID: "arquivos",
            ruleID: ruleID(isCopy: keeper != nil),
            path: file.path, action: .trash, size: file.size, outcome: .started)
        try record(entry, after: nil)

        // Writing the history takes time, enough for a program to save over the file.
        willMove()
        guard Self.isStill(file), keeper.map(Self.isStill) ?? true,
            // Also what a program changed while putting the old date back.
            keeper == nil || zip(compared, [file, keeper].map { $0.flatMap(Self.changeTime) }).allSatisfy(Self.isEqual)
        else {
            let reason = "Mudou logo antes de ser movido, ou a cópia que fica mudou. Nada foi tocado."
            entry.date = Date()
            entry.outcome = .failed
            entry.detail = reason
            try record(entry, after: .refused(reason))
            return .refused(reason)
        }

        let outcome: ApplyResult.Outcome
        do {
            let destination = try trash(URL(fileURLWithPath: file.path, isDirectory: false))
            var arrived = stat()
            // A file swapped in at the last instant would show here. The Trash may
            // not be readable, and then there is nothing to compare.
            if let destination, lstat(destination.path, &arrived) == 0, !file.isSame(arrived) {
                let message = "o que chegou à Lixeira não é o arquivo conferido, confira lá"
                entry.outcome = .partial
                entry.detail = message
                entry.trashPath = destination.path
                outcome = .partial(message)
            } else if let keeper, !Self.isStill(keeper) {
                let message = "a cópia que ficaria mudou nesse instante, esta está na Lixeira"
                entry.outcome = .partial
                entry.detail = message
                entry.trashPath = destination?.path
                outcome = .partial(message)
            } else {
                entry.outcome = .trashed
                entry.detail = keeper.map { "ficou a cópia \($0.path)" }
                entry.trashPath = destination?.path
                outcome = .trashed(destination?.path)
            }
        } catch {
            let message = Self.describe(error)
            entry.outcome = .failed
            entry.detail = message
            outcome = .failed(message)
        }
        entry.date = Date()
        try record(entry, after: outcome)
        return outcome
    }

    private func ruleID(isCopy: Bool) -> String {
        switch purpose {
        case .personal: isCopy ? "duplicado" : "arquivo"
        case .installers: "instalador"
        case .logs: "log"
        }
    }

    /// Asking takes a third of a second, and there may be hundreds of logs: for them an
    /// answer counts for a moment.
    private final class OpenFiles {
        private let inUse: InUseGuard
        private let reuse: Duration
        private var last: (snapshot: InUseSnapshot, at: ContinuousClock.Instant)?

        init(_ inUse: InUseGuard, reuse: Duration) {
            self.inUse = inUse
            self.reuse = reuse
        }

        func snapshot() throws -> InUseSnapshot {
            if let last, ContinuousClock.now - last.at < reuse { return last.snapshot }
            // Counted from before asking.
            let now = ContinuousClock.now
            let snapshot = try inUse.snapshot()
            last = (snapshot, now)
            return snapshot
        }
    }

    /// Unlike the modification date, no program can choose it.
    private static func changeTime(_ file: FoundFile) -> timespec? {
        var info = stat()
        return lstat(file.path, &info) == 0 ? info.st_ctimespec : nil
    }

    private static func isEqual(_ one: timespec?, _ other: timespec?) -> Bool {
        guard let one, let other else { return false }
        return one.tv_sec == other.tv_sec && one.tv_nsec == other.tv_nsec
    }

    /// The path leads, through no link, to the very file that was checked.
    private static func isStill(_ file: FoundFile) -> Bool {
        let components = SafetyFS.split(file.path)
        guard let name = components.last else { return false }
        let parent = open(
            SafetyFS.join(components.dropLast()), O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard parent >= 0 else { return false }
        defer { close(parent) }
        var info = stat()
        return fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 && file.matches(info)
    }

    /// Flags that stop a move: locked in Finder, or append only.
    private static let lockedFlags = UInt32(UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND)

    /// Why `file` may not be moved now, or `nil`. Never makes iCloud download anything.
    /// Without `processes`, does not say whether it is in use.
    private func refusal(_ file: FoundFile, processes: InUseSnapshot?) -> String? {
        do {
            return try Remover.withoutDownloads { check(file, processes: processes) }
        } catch {
            return Self.describe(error)
        }
    }

    /// Why the copy that stays does not vouch for the ones that go, or `nil`.
    private func refusal(keeper: FoundFile, leaving: Set<SafetyFS.ID>) -> String? {
        guard !leaving.contains(keeper.identity) else { return "Nenhuma cópia ficaria." }
        guard Self.isStill(keeper) else { return "A cópia que fica mudou ou não está mais lá." }
        var info = stat()
        guard lstat(keeper.path, &info) == 0, info.st_flags & UInt32(UF_HIDDEN | SF_DATALESS) == 0 else {
            return "A cópia que fica ficou oculta ou só está no iCloud."
        }
        let folder = Array(SafetyFS.split(keeper.path).dropLast())
        return FileExclusions(protectedPaths: config.protectedPaths, home: home).reason(downTo: folder)
            .map { "A cópia que fica está num lugar que não conta: \($0)." }
    }

    private func check(_ file: FoundFile, processes: InUseSnapshot?) -> String? {
        let url = URL(fileURLWithPath: file.path, isDirectory: false)
        let logs = purpose == .logs ? LogScanner(config: config, home: home) : nil
        do {
            try PathGuard(
                allowedRoots: (logs.map { [SafetyFS.join($0.root)] } ?? config.fileRoots ?? []).map { URL(fileURLWithPath: $0) },
                protectedPaths: config.protectedPaths.map { URL(fileURLWithPath: $0) }
            ).check(url)
        } catch GuardError.protectedPath {
            return "Está numa pasta protegida."
        } catch {
            return "Não está mais onde a varredura viu, ou fica fora das pastas escolhidas."
        }

        var info = stat()
        guard lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            return "Não é mais um arquivo comum."
        }
        guard file.matches(info) else { return "Mudou desde a varredura." }
        guard info.st_flags & Self.lockedFlags == 0 else { return "Está bloqueado no Finder." }
        guard info.st_flags & UInt32(UF_HIDDEN | SF_DATALESS) == 0,
            !url.lastPathComponent.hasPrefix(".")
        else { return "O arquivo ficou oculto ou só está no iCloud." }

        if let logs {
            if let reason = logs.reason(file) { return reason }
        } else {
            let folder = Array(SafetyFS.split(file.path).dropLast())
            let exclusions = FileExclusions(protectedPaths: config.protectedPaths, home: home)
            if let reason = exclusions.reason(downTo: folder) { return "A pasta não pode ser mexida: \(reason)." }
            if purpose == .installers, !InstallerScanner.isInstaller(file.path) { return "Não é um instalador." }
        }
        // A working directory cannot be a file, so only open files count.
        if let process = processes?.users(of: file.path, project: file.path).first {
            return process.refusal
        }
        return nil
    }

    private struct HistoryFailure: Error {
        var detail: String
        var outcome: ApplyResult.Outcome?
    }

    private func record(_ entry: HistoryEntry, after outcome: ApplyResult.Outcome?) throws {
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
