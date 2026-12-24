import Darwin
import Foundation

public struct FileReview: Sendable, Equatable {
    public var items: [FoundFile]
    public var refused: [Refusal]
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

    public let config: Config

    private let history: HistoryStore
    private let trash: Remover.Trash
    private let inUse: InUseGuard
    private let home: URL

    /// `config.fileRoots` and `config.protectedPaths` must be absolute.
    public init(
        config: Config, history: HistoryStore = HistoryStore(), trash: @escaping Remover.Trash = Remover.systemTrash,
        inUse: InUseGuard = InUseGuard(), home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        self.config = config
        self.history = history
        self.trash = trash
        self.inUse = inUse
        self.home = home
    }

    /// Read only. Says what `apply` would do.
    public func review(_ files: [FoundFile]) throws -> FileReview {
        let processes = try inUse.snapshot()
        var review = FileReview(items: [], refused: [])
        var seen = Set<String>()
        for file in files where seen.insert(file.path).inserted {
            if let reason = refusal(file, processes: processes) {
                review.refused.append(Refusal(path: file.path, reason: reason))
            } else {
                review.items.append(file)
            }
        }
        return review
    }

    /// Acts on a confirmed review. Every file is checked again right before it is
    /// moved, and only what was confirmed is touched.
    public func apply(
        _ confirmed: FileReview, progress: (@Sendable (String) -> Void)? = nil
    ) throws -> [FileResult] {
        var results: [FileResult] = []
        for (index, file) in confirmed.items.enumerated() {
            progress?("Movendo \(index + 1)/\(confirmed.items.count): \(file.path)")
            do {
                results.append(FileResult(file: file, outcome: try move(file)))
            } catch let failure as HistoryFailure {
                if let outcome = failure.outcome { results.append(FileResult(file: file, outcome: outcome)) }
                throw Failure.historyUnavailable(failure.detail, done: results)
            }
        }
        return results
    }

    private func move(_ file: FoundFile) throws -> ApplyResult.Outcome {
        do {
            if let reason = refusal(file, processes: try inUse.snapshot()) { return .refused(reason) }
        } catch {
            return .refused(Self.describe(error))
        }

        var entry = HistoryEntry(
            date: Date(), operationID: UUID().uuidString, planID: "arquivos", ruleID: "arquivo",
            path: file.path, action: .trash, size: file.size, outcome: .started)
        try record(entry, after: nil)

        let outcome: ApplyResult.Outcome
        do {
            let destination = try trash(URL(fileURLWithPath: file.path, isDirectory: false))
            var arrived = stat()
            // A file swapped in at the last instant would show here. The Trash may
            // not be readable, and then there is nothing to compare.
            if let destination, lstat(destination.path, &arrived) == 0, UInt64(arrived.st_ino) != file.inode {
                let message = "o que chegou à Lixeira não é o arquivo conferido, confira lá"
                entry.outcome = .partial
                entry.detail = message
                entry.trashPath = destination.path
                outcome = .partial(message)
            } else {
                entry.outcome = .trashed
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

    /// Why `file` may not be moved now, or `nil`.
    private func refusal(_ file: FoundFile, processes: InUseSnapshot) -> String? {
        let url = URL(fileURLWithPath: file.path, isDirectory: false)
        do {
            try PathGuard(
                allowedRoots: (config.fileRoots ?? []).map { URL(fileURLWithPath: $0) },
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
        guard UInt64(truncatingIfNeeded: info.st_dev) == file.device, UInt64(info.st_ino) == file.inode,
            info.st_size == file.length, FileScanner.date(info.st_mtimespec) == file.modified
        else { return "Mudou desde a varredura." }
        guard info.st_flags & UInt32(UF_HIDDEN | SF_DATALESS) == 0,
            !url.lastPathComponent.hasPrefix(".")
        else { return "O arquivo ficou oculto ou só está no iCloud." }

        let components = SafetyFS.split(file.path)
        let exclusions = FileExclusions(protectedPaths: config.protectedPaths, home: home)
        if let reason = exclusions.reason(downTo: Array(components.dropLast())) {
            return "A pasta não pode ser mexida: \(reason)."
        }
        // A working directory cannot be a file, so only open files count.
        if let process = processes.users(of: file.path, project: file.path).first {
            return "Em uso pelo processo \(process.command) (pid \(process.pid)). Feche-o e tente de novo."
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
