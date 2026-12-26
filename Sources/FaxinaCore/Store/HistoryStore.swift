import Foundation

public enum HistoryStoreError: Error, Equatable, Sendable, LocalizedError {
    case symbolicLink(String)
    case notRegularFile(String)
    case hardLink(String)
    case readFailed(path: String, detail: String)
    case writeFailed(path: String, detail: String)

    public var errorDescription: String? {
        switch self {
        case .symbolicLink(let path):
            return "O histórico não segue links simbólicos: \(path)"
        case .notRegularFile(let path):
            return "O histórico não é um arquivo comum: \(path)"
        case .hardLink(let path):
            return "O histórico tem mais de um nome no disco (hard link), por isso não será alterado: \(path)"
        case .readFailed(let path, let detail):
            return "Não foi possível ler o histórico \(path): \(detail)"
        case .writeFailed(let path, let detail):
            return "Não foi possível gravar o histórico em \(path): \(detail)"
        }
    }
}

public struct HistoryEntry: Codable, Sendable, Equatable {
    public enum Outcome: String, Codable, Sendable {
        /// Written before acting; alone, the action is still running or was interrupted.
        case started
        case deleted, trashed, failed
        /// What `action` says, for the ones that remove nothing.
        case done
        /// Failed after removing part of the content.
        case partial
    }

    public var date: Date
    public var operationID: String
    public var planID: String
    public var ruleID: String
    public var path: String
    public var action: ActionKind
    public var size: Int64
    public var outcome: Outcome
    public var trashPath: String?
    public var detail: String?

    /// A tool cleaned its own files, inside `path`: the folder itself was not removed.
    public var ranCommand: Bool { planID == ToolCleaner.planID }

    public init(
        date: Date, operationID: String, planID: String, ruleID: String, path: String,
        action: ActionKind, size: Int64, outcome: Outcome, trashPath: String? = nil, detail: String? = nil
    ) {
        self.date = date
        self.operationID = operationID
        self.planID = planID
        self.ruleID = ruleID
        self.path = path
        self.action = action
        self.size = size
        self.outcome = outcome
        self.trashPath = trashPath
        self.detail = detail
    }
}

/// What was removed, and when.
public struct HistoryStore: Sendable {
    public let fileURL: URL
    private var file: HistoryFile<HistoryEntry> { HistoryFile(fileURL: fileURL) }

    /// Defaults to `~/.faxina/history.jsonl`.
    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".faxina/history.jsonl")
    }

    /// The applier does not act if this throws.
    public func append(_ entry: HistoryEntry) throws { try file.append(entry) }

    /// Oldest first, in the order they were appended. Damaged lines are skipped.
    public func entries() throws -> [HistoryEntry] { try file.entries() }

    /// One entry per operation (the last one written), newest first.
    public static func latestPerOperation(_ entries: [HistoryEntry]) -> [HistoryEntry] {
        var seen: Set<String> = []
        return entries.reversed().filter { seen.insert($0.operationID).inserted }
    }
}

/// JSON Lines, one entry per line, only ever appended to.
struct HistoryFile<Entry: Codable>: Sendable {
    let fileURL: URL

    /// Returns only once the entry is on disk: every doubt is an error.
    func append(_ entry: Entry) throws {
        let path = fileURL.path
        func failure(_ detail: String) -> HistoryStoreError { .writeFailed(path: path, detail: detail) }
        func systemFailure() -> HistoryStoreError { failure(SystemMessage.describe(errno: errno)) }

        var line: Data
        do {
            line = try Self.encoder().encode(entry)
        } catch {
            throw failure("o registro não pôde ser convertido")
        }
        line.append(Self.newline)

        let folder = fileURL.deletingLastPathComponent()
        do {
            // The history lists local paths: keep the folder private to the user.
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            if Self.isSymbolicLink(folder.path) { throw HistoryStoreError.symbolicLink(folder.path) }
            throw failure(SystemMessage.describe(error))
        }

        // The file is opened relative to the folder, so neither can be swapped for a link in between.
        let directory = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else {
            let code = errno
            if Self.isSymbolicLink(folder.path) { throw HistoryStoreError.symbolicLink(folder.path) }
            throw failure(SystemMessage.describe(errno: code))
        }
        defer { close(directory) }

        // O_NONBLOCK: a pipe in place of the file must not hang the program.
        let file = openat(
            directory, fileURL.lastPathComponent,
            O_RDWR | O_APPEND | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, mode_t(0o600))
        guard file >= 0 else {
            let code = errno
            if Self.isSymbolicLink(path) { throw HistoryStoreError.symbolicLink(path) }
            throw failure(SystemMessage.describe(errno: code))
        }
        defer { close(file) }

        var info = stat()
        guard fstat(file, &info) == 0 else { throw systemFailure() }
        guard info.st_mode & S_IFMT == S_IFREG else { throw HistoryStoreError.notRegularFile(path) }
        // Another name for the same file would receive the lines too.
        guard info.st_nlink == 1 else { throw HistoryStoreError.hardLink(path) }
        // The mode given to `openat` is subject to the umask.
        guard fchmod(file, 0o600) == 0 else { throw systemFailure() }

        // A write cut short earlier left no newline: do not glue this entry to it.
        if info.st_size > 0 {
            var last: UInt8 = 0
            guard pread(file, &last, 1, info.st_size - 1) == 1 else { throw systemFailure() }
            if last != Self.newline { line.insert(Self.newline, at: line.startIndex) }
        }

        // A single write, so that concurrent appends do not interleave.
        var written: Int
        repeat {
            written = line.withUnsafeBytes { write(file, $0.baseAddress, $0.count) }
        } while written == -1 && errno == EINTR
        guard written >= 0 else { throw systemFailure() }
        guard written == line.count else { throw failure("só parte do registro foi gravada") }

        // `fsync` leaves data in the drive cache; `F_FULLFSYNC` is missing on some volumes.
        if fcntl(file, F_FULLFSYNC) == -1 {
            guard [ENOTSUP, ENOTTY, EINVAL].contains(errno), fsync(file) == 0 else { throw systemFailure() }
        }
        // A file that may be new also needs its name on disk.
        if info.st_size == 0, fsync(directory) != 0 { throw systemFailure() }
    }

    /// Oldest first, in the order they were appended. Lines that cannot be read
    /// (cut short or damaged) are skipped.
    func entries() throws -> [Entry] {
        let decoder = Self.decoder()
        return try contents()
            .split(separator: Self.newline)
            .compactMap { try? decoder.decode(Entry.self, from: Data($0)) }
    }

    /// Empty when the file does not exist.
    private func contents() throws -> Data {
        let path = fileURL.path
        let folder = fileURL.deletingLastPathComponent().path
        if Self.isSymbolicLink(folder) { throw HistoryStoreError.symbolicLink(folder) }

        let file = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else {
            let code = errno
            if code == ENOENT { return Data() }
            if Self.isSymbolicLink(path) { throw HistoryStoreError.symbolicLink(path) }
            throw HistoryStoreError.readFailed(path: path, detail: SystemMessage.describe(errno: code))
        }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)

        var info = stat()
        guard fstat(file, &info) == 0 else {
            throw HistoryStoreError.readFailed(path: path, detail: SystemMessage.describe(errno: errno))
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw HistoryStoreError.notRegularFile(path) }
        do {
            return try handle.readToEnd() ?? Data()
        } catch {
            throw HistoryStoreError.readFailed(path: path, detail: SystemMessage.describe(error))
        }
    }

    private static var newline: UInt8 { UInt8(ascii: "\n") }

    private static func isSymbolicLink(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFLNK
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        // Never pretty printed: an entry must stay on one line.
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(PlanDate.string(from: date))
        }
        return encoder
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            guard let date = PlanDate.date(from: try container.decode(String.self)) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Data inválida")
            }
            return date
        }
        return decoder
    }
}
