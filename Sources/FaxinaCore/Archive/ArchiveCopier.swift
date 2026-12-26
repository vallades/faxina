import CryptoKit
import Darwin
import Foundation

public struct ArchiveProgress: Sendable, Equatable {
    public enum Phase: Sendable { case copying, verifying }
    public var phase: Phase
    /// In bytes, over the two phases: everything is written once and read back once.
    public var done: Int64
    public var total: Int64
    public var item: String
}

/// Copies an item into a folder of its own on the disk, then reads it all back.
struct ArchiveCopier {
    struct Hooks: Sendable {
        /// Before each piece is written. Not 0: the error to pretend the disk gave.
        var willWrite: @Sendable (String) -> Int32 = { _ in 0 }
        /// After each file was copied, with its path inside the item.
        var didCopy: @Sendable (String) -> Void = { _ in }
        /// Between writing everything and reading it back.
        var willVerify: @Sendable () -> Void = {}
        /// Between reading it back and giving it its name.
        var willPublish: @Sendable () -> Void = {}
        /// Puts everything on the disk itself, not on its way there. 0, or the error.
        var sync: @Sendable (String) -> Int32 = {
            sync_volume_np($0, Int32(SYNC_VOLUME_FULLSYNC | SYNC_VOLUME_WAIT)) == 0 ? 0 : errno
        }
    }

    let source: ArchiveSource
    /// The name the item gets.
    let name: String
    let volume: ArchiveVolume
    /// The open folder that receives it.
    let work: Int32
    let total: Int64
    let hooks: Hooks
    let progress: @Sendable (ArchiveProgress) -> Void

    struct Copied {
        var items: [ArchiveManifest.Item] = []
        /// Files and folders that arrived without some tag, icon or comment.
        var withoutAttributes = 0
    }

    func copy() throws -> Copied {
        var copied = Copied()
        var done: Int64 = 0
        let parents = Parents(work)
        /// By the folder that holds them.
        var companions: [String: [ArchiveSource.Entry]] = [:]

        func copy(_ entry: ArchiveSource.Entry, _ path: String, in parent: Int32, replacing: Bool = false) throws {
            let item = try copyFile(entry, in: parent, path, replacing: replacing, &copied.withoutAttributes) {
                done += $0
                progress(ArchiveProgress(phase: .copying, done: done, total: total * 2, item: path))
            }
            copied.items.append(item)
            hooks.didCopy(entry.relative)
        }

        try source.walk(
            visit: { entry in
                let path = self.path(entry.relative)
                let parent = try parents.folder(of: path)
                let last = (path as NSString).lastPathComponent
                switch entry.kind {
                case .folder:
                    guard mkdirat(parent, last, S_IRWXU) == 0 else { throw Self.disk(errno, path) }
                    copied.items.append(.init(path: path, kind: .folder))
                case .link:
                    guard let target = ArchiveFile.target(entry.name, in: entry.directory) else {
                        throw Self.original(errno, path)
                    }
                    var item = ArchiveManifest.Item(path: path, kind: .link, sha256: ArchiveFile.digest(ofTarget: target))
                    if volume.keepsLinks {
                        guard symlinkat(target, parent, last) == 0 else { throw Self.disk(errno, path) }
                    } else {
                        item.isMissing = true
                    }
                    copied.items.append(item)
                case .file:
                    if isCompanion(entry) {
                        companions[(path as NSString).deletingLastPathComponent, default: []].append(entry)
                    } else {
                        try copy(entry, path, in: parent)
                    }
                case nil: throw Self.changed(path)
                }
            },
            leave: { entry in
                // Only now: writing inside changes the date of a folder.
                guard OpenFolder.isDirectory(entry.info) else { return }
                let path = self.path(entry.relative)
                let folder = openat(work, path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
                guard folder >= 0 else { throw Self.disk(errno, path) }
                defer { close(folder) }
                let original = openat(entry.directory, entry.name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard original >= 0 else { throw Self.original(errno, path) }
                defer { close(original) }
                for var companion in companions.removeValue(forKey: path) ?? [] {
                    companion.directory = original
                    try copy(companion, self.path(companion.relative), in: folder, replacing: true)
                }
                if hasCompanion(entry) || ArchiveFile.copyAttributes(from: original, to: folder) > 0 {
                    copied.withoutAttributes += 1
                }
                ArchiveFile.copyDates(of: entry.info, to: folder)
            })
        return copied
    }

    private func path(_ relative: String) -> String { relative.isEmpty ? name : name + "/" + relative }

    /// Where attributes go to a `._` file, one with that name in the original would
    /// be mixed up with it.
    private func hasCompanion(_ entry: ArchiveSource.Entry) -> Bool {
        guard !volume.isNative else { return false }
        let companion = Array("._".utf8CString.dropLast()) + entry.name
        return faccessat(entry.directory, companion, F_OK, AT_SYMLINK_NOFOLLOW) == 0
    }

    /// One of those `._` files. It goes after the file it belongs to: macOS writes
    /// there on its own as soon as that one is created, and that is what it replaces.
    private func isCompanion(_ entry: ArchiveSource.Entry) -> Bool {
        let mark = Array("._".utf8CString.dropLast())
        guard !volume.isNative, !entry.relative.isEmpty, entry.name.starts(with: mark), entry.name.count > 3 else {
            return false
        }
        return faccessat(entry.directory, Array(entry.name.dropFirst(2)), F_OK, AT_SYMLINK_NOFOLLOW) == 0
    }

    private func copyFile(
        _ entry: ArchiveSource.Entry, in parent: Int32, _ path: String, replacing: Bool,
        _ withoutAttributes: inout Int, progress: (Int64) -> Void
    ) throws -> ArchiveManifest.Item {
        let original = openat(entry.directory, entry.name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard original >= 0 else { throw Self.original(errno, path) }
        defer { close(original) }
        func check() throws {
            var now = stat()
            guard fstat(original, &now) == 0 else { throw Self.original(errno, path) }
            guard Self.isSame(now, entry.info) else { throw Self.changed(path) }
        }
        try check()

        // Never over something that is there, but for what macOS wrote by itself.
        let copy = openat(
            parent, (path as NSString).lastPathComponent,
            O_RDWR | O_CREAT | (replacing ? O_TRUNC : O_EXCL) | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC,
            mode_t(S_IRUSR | S_IWUSR))
        guard copy >= 0 else { throw Self.disk(errno, path) }
        defer { close(copy) }
        _ = fcntl(copy, F_NOCACHE, 1)

        do {
            var hash = SHA256()
            var size: Int64 = 0
            try ArchiveFile.read(original) { bytes in
                hash.update(bufferPointer: bytes)
                let problem = hooks.willWrite(path)
                guard problem == 0 else { throw ArchiveFile.Failure(code: problem, isDisk: true) }
                try ArchiveFile.write(bytes, to: copy)
                size += Int64(bytes.count)
                progress(Int64(bytes.count))
            }
            guard size == entry.info.st_size else { throw Self.changed(path) }
            var item = ArchiveManifest.Item(
                path: path, kind: .file, size: size, modified: ArchiveManifest.text(entry.info.st_mtimespec),
                sha256: ArchiveManifest.text(hash.finalize()))
            item.forkSHA256 = try ArchiveFile.forkDigest(
                original, isDisk: false, copyingTo: volume.isNative ? copy : nil)
            if item.forkSHA256 != nil, !volume.isNative { item.isForkMissing = true }
            if hasCompanion(entry) || (!replacing && ArchiveFile.copyAttributes(from: original, to: copy) > 0) {
                withoutAttributes += 1
            }
            ArchiveFile.copyDates(of: entry.info, to: copy)
            try check()
            return item
        } catch let failure as ArchiveFile.Failure {
            throw failure.isDisk ? Self.disk(failure.code, path) : Self.original(failure.code, path)
        }
    }

    private static func isSame(_ one: stat, _ other: stat) -> Bool {
        one.st_mode & S_IFMT == S_IFREG && one.st_dev == other.st_dev && one.st_ino == other.st_ino
            && one.st_size == other.st_size && isSame(one.st_mtimespec, other.st_mtimespec)
            && isSame(one.st_ctimespec, other.st_ctimespec)
    }

    static func isSame(_ one: timespec, _ other: timespec) -> Bool {
        one.tv_sec == other.tv_sec && one.tv_nsec == other.tv_nsec
    }

    // MARK: - Reading it back

    /// Compares what the disk gives back with `items`, below the open `folder`.
    static func verify(
        _ items: [ArchiveManifest.Item], in folder: Int32, progress: (Int64, String) -> Void = { _, _ in }
    ) throws {
        let parents = Parents(folder)
        for item in items where item.isMissing != true {
            try Task.checkCancellation()
            switch item.kind {
            case .folder:
                let opened = openat(folder, item.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
                guard opened >= 0 else { throw different(item.path) }
                close(opened)
            case .link:
                let last = (item.path as NSString).lastPathComponent
                guard let parent = try? parents.folder(of: item.path),
                    let target = ArchiveFile.target(Array(last.utf8CString), in: parent),
                    ArchiveFile.digest(ofTarget: target) == item.sha256
                else { throw different(item.path) }
            case .file:
                let copy = openat(folder, item.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
                guard copy >= 0 else { throw different(item.path) }
                defer { close(copy) }
                var info = stat()
                guard fstat(copy, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size == item.size else {
                    throw different(item.path)
                }
                ArchiveFile.forget(copy, size: info.st_size)
                do {
                    let read = try ArchiveFile.digest(copy, isDisk: true) { progress($0, item.path) }
                    guard read.sha == item.sha256, read.size == item.size else { throw different(item.path) }
                    if item.isForkMissing != true, let fork = item.forkSHA256 {
                        guard try ArchiveFile.forkDigest(copy, isDisk: true) == fork else { throw different(item.path) }
                    }
                } catch let failure as ArchiveFile.Failure {
                    throw disk(failure.code, item.path)
                }
            }
        }
    }

    // MARK: - The original, again

    /// Throws unless the original still is what was copied. A file touched after `since`
    /// is read again: opening one is enough for macOS to note the date on it.
    static func compare(_ source: ArchiveSource, with items: [ArchiveManifest.Item], since: Date) throws {
        guard let name = items.first?.path else { throw changed("") }
        let known = Dictionary(items.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = 0
        try source.walk(visit: { entry in
            let path = entry.relative.isEmpty ? name : name + "/" + entry.relative
            guard let item = known[path], item.kind == entry.kind else { throw changed(path) }
            seen += 1
            switch item.kind {
            case .folder: break
            case .link:
                guard let target = ArchiveFile.target(entry.name, in: entry.directory),
                    ArchiveFile.digest(ofTarget: target) == item.sha256
                else { throw changed(path) }
            case .file:
                guard entry.info.st_size == item.size else { throw changed(path) }
                if ArchiveManifest.text(entry.info.st_mtimespec) == item.modified,
                    OpenFolder.date(entry.info.st_ctimespec) < since
                { return }
                let file = openat(entry.directory, entry.name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                guard file >= 0 else { throw original(errno, path) }
                defer { close(file) }
                do {
                    guard try ArchiveFile.digest(file, isDisk: false).sha == item.sha256,
                        try ArchiveFile.forkDigest(file, isDisk: false) == item.forkSHA256
                    else { throw changed(path) }
                } catch let failure as ArchiveFile.Failure {
                    throw original(failure.code, path)
                }
            }
        })
        guard seen == items.count else { throw changed(name) }
    }

    // MARK: - Messages

    struct Problem: Error, Equatable { var message: String }

    static func changed(_ path: String) -> Problem {
        Problem(message: "O original mudou durante a cópia: \(ArchiveCheck.shown(path)).")
    }

    static func different(_ path: String) -> Problem {
        Problem(message: "O que foi lido de volta do HD não é igual ao original: \(ArchiveCheck.shown(path)).")
    }

    static func original(_ code: Int32, _ path: String) -> Problem {
        Problem(message: "Não foi possível ler \(ArchiveCheck.shown(path)): \(SystemMessage.describe(errno: code)).")
    }

    static func disk(_ code: Int32, _ path: String) -> Problem {
        switch code {
        case ENXIO, ENODEV, ENOENT, EBADF, ESTALE:
            Problem(message: "O HD foi desconectado, ou a cópia foi mexida por fora: \(ArchiveCheck.shown(path)).")
        case EEXIST:
            Problem(message: "Para o HD, dois itens da mesma pasta têm o mesmo nome: \(ArchiveCheck.shown(path)).")
        case EIO: Problem(message: "O HD deu erro em \(ArchiveCheck.shown(path)). Ele pode ter sido desconectado ou estar com defeito.")
        default:
            Problem(message: "Não foi possível gravar \(ArchiveCheck.shown(path)) no HD: \(SystemMessage.describe(errno: code)).")
        }
    }
}

/// Keeps open the last folder used: files come one folder at a time.
private final class Parents {
    private let base: Int32
    private var last: (path: String, descriptor: Int32)?

    init(_ base: Int32) { self.base = base }
    deinit { if let last { close(last.descriptor) } }

    /// The folder that holds `path`, reached through no link.
    func folder(of path: String) throws -> Int32 {
        let parent = (path as NSString).deletingLastPathComponent
        guard !parent.isEmpty else { return base }
        if let last, last.path == parent { return last.descriptor }
        let opened = openat(base, parent, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard opened >= 0 else { throw ArchiveCopier.disk(errno, path) }
        if let last { close(last.descriptor) }
        last = (parent, opened)
        return opened
    }
}
