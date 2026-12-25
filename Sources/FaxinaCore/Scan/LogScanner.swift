import Darwin
import Foundation

/// The old logs of one folder of `~/Library/Logs`.
public struct LogGroup: Sendable, Equatable, Identifiable {
    /// The folder, or `~/Library/Logs` itself for the ones loose in it.
    public var path: String
    /// Name of the folder. `nil` for the loose ones.
    public var name: String?
    /// Largest first.
    public var files: [FoundFile]

    public var id: String { path }
    public var size: Int64 { FoundFile.space(of: files) }

    public init(path: String, name: String?, files: [FoundFile]) {
        self.path = path
        self.name = name
        self.files = files
    }
}

/// Looks for logs and crash reports that nothing wrote to nor opened for a month.
/// Read only: this type cannot remove anything.
///
/// The only place it looks is `~/Library/Logs`, and the configuration can only take
/// folders out of it. A file whose name does not say that it is a log is left out.
struct LogScanner: Sendable {
    static let minimumAge: TimeInterval = 30 * 24 * 3600

    /// Physical form of `~/Library/Logs`.
    let root: [String]
    private let exclusions: FileExclusions

    init(config: Config, home: URL) {
        root = SafetyFS.canonical(SafetyFS.split(home.path)) + ["Library", "Logs"]
        exclusions = FileExclusions(protectedPaths: config.protectedPaths, home: home)
    }

    struct Result: Sendable, Equatable {
        var groups: [LogGroup] = []
        var skipped: [Skipped] = []
    }

    /// Throws `CancellationError` when the task is cancelled.
    func scan() throws -> Result {
        try Remover.withoutDownloads { try walk() }
    }

    private func walk() throws -> Result {
        var result = Result()
        let place = SafetyFS.join(root)
        if case .failure(let error) = SafetyFS.lstat(place), error.isMissing { return result }
        if let reason = reason(downTo: root) {
            result.skipped.append(Skipped(path: place, reason: reason, unread: true))
            return result
        }
        var files: [String: [FoundFile]] = [:]
        var pending = [root]
        var device: dev_t?
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 * 1024, alignment: 8)
        defer { buffer.deallocate() }
        while let folder = pending.popLast() {
            try Task.checkCancellation()
            let path = SafetyFS.join(folder)
            let descriptor = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
            guard descriptor >= 0 else {
                // Removed meanwhile.
                if errno != ENOENT {
                    result.skipped.append(Skipped(path: path, reason: "não foi possível ler a pasta", unread: true))
                }
                continue
            }
            defer { close(descriptor) }
            var opened = stat()
            guard fstat(descriptor, &opened) == 0, opened.st_dev == device ?? opened.st_dev else { continue }
            device = opened.st_dev
            let listed = AttributeReader.forEachEntry(of: descriptor, buffer: buffer) { entry in
                let item = folder + [entry.name]
                if entry.isDirectory {
                    if exclusions.reason(folder: item) == nil { pending.append(item) }
                } else if entry.type == VREG.rawValue, Self.isLog(entry.name),
                    let file = FileScanner.describe(item, entry: entry, exclusions: exclusions),
                    Self.isOld(file.lastActivity)
                {
                    files[item.count == root.count + 1 ? "" : item[root.count], default: []].append(file)
                }
            }
            if !listed {
                result.skipped.append(
                    Skipped(path: path, reason: "não foi possível ler tudo o que há nela", unread: true))
            }
        }
        result.groups = files.map { name, files in
            LogGroup(
                path: name.isEmpty ? place : place + "/" + name, name: name.isEmpty ? nil : name,
                files: files.sorted { $0.size != $1.size ? $0.size > $1.size : $0.path < $1.path })
        }.sorted { $0.size != $1.size ? $0.size > $1.size : $0.path < $1.path }
        return result
    }

    /// Why this file is not an old log that may go, or `nil`. Asked again right before
    /// it is moved.
    func reason(_ file: FoundFile) -> String? {
        let components = SafetyFS.split(file.path)
        guard components.count > root.count, components.starts(with: root) else {
            return "Fica fora da pasta de logs."
        }
        guard Self.isLog(components.last ?? "") else { return "O nome não é o de um log." }
        guard Self.isOld(file.modified) else { return "É um log recente." }
        return reason(downTo: Array(components.dropLast())).map { "A pasta não pode ser mexida: \($0)." }
    }

    /// For each folder from `~/Library/Logs` down, and any protected one above it.
    private func reason(downTo folder: [String]) -> String? {
        if exclusions.isProtected(downTo: folder) { return "pasta protegida" }
        guard FileExclusions.isLocal(SafetyFS.join(folder)) == true else { return "disco de rede" }
        for count in root.count...folder.count {
            if let reason = exclusions.reason(folder: Array(folder.prefix(count))) { return reason }
        }
        return nil
    }

    static func isOld(_ date: Date) -> Bool { date < Date(timeIntervalSinceNow: -minimumAge) }

    private static let extensions: Set<String> = ["log", "ips", "crash", "hang", "spin", "diag", "panic"]

    /// `app.log`, and the names that rotation gives: `app.log.1`, `app.log.old`,
    /// `app.log.2.gz`.
    static func isLog(_ name: String) -> Bool {
        var parts = name.lowercased().split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count > 1, !parts[0].isEmpty else { return false }
        if ["gz", "bz2"].contains(parts.last) { parts.removeLast() }
        while parts.count > 2, let last = parts.last,
            last == "old" || (!last.isEmpty && last.allSatisfy { $0.isASCII && $0.isNumber })
        {
            parts.removeLast()
        }
        // `000003.log` is where a database keeps what was not saved elsewhere yet.
        if parts.count == 2, parts[0].allSatisfy({ $0.isASCII && $0.isNumber }) { return false }
        return parts.count > 1 && extensions.contains(parts.last ?? "")
    }
}
