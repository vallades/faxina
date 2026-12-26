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
    /// `work` holds what an earlier copy managed to write.
    var isResuming = false
    let progress: @Sendable (ArchiveProgress) -> Void

    struct Copied {
        var items: [ArchiveManifest.Item] = []
        /// Files and folders that arrived without some tag, icon or comment.
        var withoutAttributes = 0
        /// How each file was when it was read.
        var stamps: [String: Stamp] = [:]

        /// Something of the content did not go, whatever was expected before copying.
        var isIncomplete: Bool { items.contains { $0.isMissing == true || $0.isForkMissing == true } }
    }

    /// Changes whenever a file does, or when another takes its place.
    struct Stamp: Sendable, Equatable {
        var device: Int32
        var inode: UInt64
        var changedSeconds: Int
        var changedNanoseconds: Int

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            changedSeconds = info.st_ctimespec.tv_sec
            changedNanoseconds = info.st_ctimespec.tv_nsec
        }
    }

    /// How something was when it was read, to tell later whether it still is.
    struct Look: Equatable {
        private var stamp: Stamp
        private var size: Int64
        private var modified: String
        private var type: mode_t

        init(_ info: stat) {
            stamp = Stamp(info)
            size = info.st_size
            modified = ArchiveManifest.text(info.st_mtimespec)
            type = info.st_mode & S_IFMT
            // What is inside a folder is looked at on its own, and an empty file has no
            // lasting number on exFAT and FAT32.
            if type == S_IFDIR { (size, modified, stamp.changedSeconds, stamp.changedNanoseconds) = (0, "", 0, 0) }
            if type == S_IFREG, size == 0 { stamp.inode = 0 }
        }
    }

    func copy() throws -> Copied {
        var copied = Copied()
        var done: Int64 = 0
        let parents = Parents(work)
        /// By the folder that holds them.
        var companions: [String: [ArchiveSource.Entry]] = [:]
        /// The `._` files already there, as a disk that ignores case tells them apart.
        var dotted: Set<[String]> = []

        func copy(_ entry: ArchiveSource.Entry, _ path: String, in parent: Int32, replacing: Bool = false) throws {
            if (path as NSString).lastPathComponent.hasPrefix("._"),
                !dotted.insert(SafetyFS.folded(SafetyFS.split(path))).inserted
            { throw Self.disk(EEXIST, path) }
            let item = try copyFile(entry, in: parent, path, replacing: replacing, &copied.withoutAttributes) {
                done += $0
                progress(ArchiveProgress(phase: .copying, done: done, total: total * 2, item: path))
            }
            copied.items.append(item)
            copied.stamps[path] = Stamp(entry.info)
            hooks.didCopy(entry.relative)
        }

        try source.walk(
            visit: { entry in
                let path = self.path(entry.relative)
                let parent = try parents.folder(of: path)
                let last = (path as NSString).lastPathComponent
                switch entry.kind {
                case .folder:
                    if mkdirat(parent, last, S_IRWXU) != 0 {
                        guard errno == EEXIST, isResuming else { throw Self.disk(errno, path) }
                        let there = openat(parent, last, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                        guard there >= 0 else { throw Self.notTheSame(path) }
                        close(there)
                    }
                    copied.items.append(.init(path: path, kind: .folder))
                case .link:
                    guard let target = ArchiveFile.target(entry.name, in: entry.directory) else {
                        throw Self.original(errno, path)
                    }
                    var item = ArchiveManifest.Item(path: path, kind: .link, sha256: ArchiveFile.digest(ofTarget: target))
                    if volume.keepsLinks {
                        if symlinkat(target, parent, last) != 0 {
                            guard errno == EEXIST, isResuming else { throw Self.disk(errno, path) }
                            guard ArchiveFile.target(Array(last.utf8CString), in: parent) == target else {
                                throw Self.notTheSame(path)
                            }
                        }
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
        if !volume.isNative, entry.info.st_size == ArchiveFile.linkFileSize, ArchiveFile.looksLikeLink(original) {
            throw Self.changed(path)
        }

        // Never over something that is there, but for what macOS wrote by itself.
        let last = (path as NSString).lastPathComponent
        let flags = O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
        var copy = openat(
            parent, last, flags | O_CREAT | (replacing ? O_TRUNC : O_EXCL), mode_t(S_IRUSR | S_IWUSR))
        /// Where the part left by an earlier copy ends.
        var there: Int64 = 0
        var isOld = false
        if copy < 0, errno == EEXIST, isResuming {
            copy = openat(parent, last, flags)
            var info = stat()
            if copy >= 0 {
                guard fstat(copy, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
                    info.st_size <= entry.info.st_size
                else {
                    close(copy)
                    throw Self.notTheSame(path)
                }
                there = info.st_size
                isOld = true
            }
        }
        guard copy >= 0 else { throw Self.disk(errno, path) }
        defer { close(copy) }
        _ = fcntl(copy, F_NOCACHE, 1)

        do {
            var hash = SHA256()
            var size: Int64 = 0
            try ArchiveFile.read(original) { bytes in
                hash.update(bufferPointer: bytes)
                var missing = bytes
                if size < there {
                    let same = try ArchiveFile.keep(copy, from: size, to: there, matching: bytes)
                    // Only zeros after a difference: the disk made room and was cut off
                    // before writing. Anything else is content, and is not written over.
                    guard let same else { throw Self.notTheSame(path) }
                    if same < min(Int64(bytes.count), there - size) { there = size + same }
                    missing = UnsafeRawBufferPointer(rebasing: bytes[Int(same)...])
                }
                if !missing.isEmpty {
                    let problem = hooks.willWrite(path)
                    guard problem == 0 else { throw ArchiveFile.Failure(code: problem, isDisk: true) }
                    try ArchiveFile.write(missing, to: copy, at: size + Int64(bytes.count - missing.count))
                }
                size += Int64(bytes.count)
                progress(Int64(bytes.count))
            }
            guard size == entry.info.st_size else { throw Self.changed(path) }
            if isOld, volume.isNative, try !ArchiveFile.hasStartOfFork(copy, of: original) { throw Self.notTheSame(path) }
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

    /// Compares what the disk gives back with `items`, below the open `folder`. Later than
    /// the copy, what the Finder keeps there does not count. `saw` receives how each one
    /// was when it was read. `skipsCompanions`: macOS changes the `._` files by itself, on
    /// disks that have them, when something is noted about the file they belong to.
    static func verify(
        _ items: [ArchiveManifest.Item], in folder: Int32, isNew: Bool = true, skipsCompanions: Bool = false,
        saw: (String, Look) -> Void = { _, _ in }, progress: (Int64, String) -> Void = { _, _ in }
    ) throws {
        let parents = Parents(folder)
        let paths = skipsCompanions ? Set(items.map(\.path)) : []
        for item in items where item.isMissing != true && (isNew || !isWindow(item.path, item.kind)) {
            if skipsCompanions, let owner = owner(ofCompanion: item.path), paths.contains(owner) { continue }
            try Task.checkCancellation()
            switch item.kind {
            case .folder:
                let opened = openat(folder, item.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
                guard opened >= 0 else { throw missing(errno, item.path) }
                defer { close(opened) }
                var info = stat()
                guard fstat(opened, &info) == 0 else { throw disk(errno, item.path) }
                saw(item.path, Look(info))
            case .link:
                let last = (item.path as NSString).lastPathComponent
                let parent = try parents.folder(of: item.path)
                var info = stat()
                guard fstatat(parent, last, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw missing(errno, item.path) }
                saw(item.path, Look(info))
                guard let target = ArchiveFile.target(Array(last.utf8CString), in: parent),
                    ArchiveFile.digest(ofTarget: target) == item.sha256
                else { throw different(item.path) }
            case .file:
                let copy = openat(folder, item.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
                guard copy >= 0 else { throw missing(errno, item.path) }
                defer { close(copy) }
                var info = stat()
                guard fstat(copy, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size == item.size else {
                    throw different(item.path)
                }
                saw(item.path, Look(info))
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

    /// The item at `path`, on the disk, has all of `items` under the very same names, and
    /// nothing else. A disk that ignores case may have put two together, and an earlier copy
    /// may have left something that the original had with another name.
    static func checkNothingElse(at path: String, than items: [ArchiveManifest.Item], isNative: Bool) throws {
        guard let name = items.first?.path else { return }
        let expected = items.filter { $0.isMissing != true && !isWindow($0.path, $0.kind) }.map(\.path)
        let known = Set(expected)
        var seen = 0
        do {
            try ArchiveSource(path: path).walk(visit: { entry in
                let path = entry.relative.isEmpty ? name : name + "/" + entry.relative
                if isWindow(path, entry.kind) { return }
                if known.contains(path) { return seen += 1 }
                if !isNative, let owner = owner(ofCompanion: path), known.contains(owner) { return }
                throw Problem(
                    message: "A cópia no HD tem \(ArchiveCheck.shown(path)), que não está no original com esse nome. "
                        + "Comece outra cópia, com outro nome.")
            })
        } catch is RemoverError {
            throw Problem(message: "A cópia foi mexida no HD antes de terminar.")
        }
        guard seen == expected.count else {
            throw Problem(message: "Para o HD, dois itens da mesma pasta têm o mesmo nome. A cópia não ficou completa.")
        }
    }

    /// `a/foto.jpg` for `a/._foto.jpg`, where macOS keeps what the disk has no room for.
    private static func owner(ofCompanion path: String) -> String? {
        let last = (path as NSString).lastPathComponent
        guard last.hasPrefix("._"), last.count > 2 else { return nil }
        let folder = (path as NSString).deletingLastPathComponent
        return (folder.isEmpty ? "" : folder + "/") + last.dropFirst(2)
    }

    /// Everything is still as `looks` says, below the open `folder`. Reads no content.
    static func lookAgain(_ looks: [String: Look], in folder: Int32) throws {
        for (path, look) in looks {
            try Task.checkCancellation()
            var info = stat()
            guard fstatat(folder, path, &info, AT_SYMLINK_NOFOLLOW_ANY) == 0 else { throw missing(errno, path) }
            guard Look(info) == look else {
                throw Problem(message: "A cópia foi mexida no HD durante a conferência: \(ArchiveCheck.shown(path)). Tente de novo.")
            }
        }
    }

    // MARK: - The original, again

    /// Written by the Finder whenever someone looks at a folder. It holds how the window
    /// looked, and it is no reason to throw away hours of copying.
    static let finderFile = ".DS_Store"

    private static func isWindow(_ path: String, _ kind: ArchiveManifest.Kind?) -> Bool {
        kind == .file && path.hasSuffix("/" + finderFile)
    }

    /// Throws unless the original still is what was copied. A file is read again unless it
    /// is the very one that was read, from before `since`, on a disk that can tell.
    static func compare(
        _ source: ArchiveSource, with items: [ArchiveManifest.Item], stamps: [String: Stamp], since: Date,
        saw: (String, Look) -> Void = { _, _ in }, progress: (Int64, String) -> Void = { _, _ in }
    ) throws {
        guard let name = items.first?.path else { throw changed("") }
        let known = Dictionary(items.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = 0
        try source.walk(visit: { entry in
            let path = entry.relative.isEmpty ? name : name + "/" + entry.relative
            if isWindow(path, entry.kind) { return }
            guard let item = known[path], item.kind == entry.kind else { throw changed(path) }
            seen += 1
            saw(path, Look(entry.info))
            switch item.kind {
            case .folder: break
            case .link:
                guard let target = ArchiveFile.target(entry.name, in: entry.directory),
                    ArchiveFile.digest(ofTarget: target) == item.sha256
                else { throw changed(path) }
            case .file:
                guard entry.info.st_size == item.size else { throw changed(path) }
                if source.notesChanges, stamps[path] == Stamp(entry.info),
                    ArchiveManifest.text(entry.info.st_mtimespec) == item.modified,
                    OpenFolder.date(entry.info.st_ctimespec) < since
                { return progress(entry.info.st_size, path) }
                let file = openat(entry.directory, entry.name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                guard file >= 0 else { throw original(errno, path) }
                defer { close(file) }
                do {
                    guard try ArchiveFile.digest(file, isDisk: false, progress: { progress($0, path) }).sha == item.sha256,
                        try ArchiveFile.forkDigest(file, isDisk: false) == item.forkSHA256
                    else { throw changed(path) }
                } catch let failure as ArchiveFile.Failure {
                    throw original(failure.code, path)
                }
            }
        })
        guard seen == items.count(where: { !isWindow($0.path, $0.kind) }) else { throw changed(name) }
    }

    /// The original, called `name` in `looks`, is still as they say, with nothing new.
    static func lookAgain(_ looks: [String: Look], at source: ArchiveSource, named name: String) throws {
        var seen = 0
        try source.walk(visit: { entry in
            let path = entry.relative.isEmpty ? name : name + "/" + entry.relative
            if isWindow(path, entry.kind) { return }
            guard looks[path] == Look(entry.info) else { throw changed(path) }
            seen += 1
        })
        guard seen == looks.count else { throw changed(name) }
    }

    // MARK: - Messages

    struct Problem: Error, Equatable {
        var message: String
        /// The disk answered, and what it has is something else.
        var isDifferent = false
        /// The disk could not read what it has.
        var isFaulty = false
    }

    static func changed(_ path: String) -> Problem {
        Problem(message: "O original mudou desde o começo da cópia: \(ArchiveCheck.shown(path)).")
    }

    /// Of what an earlier copy left.
    static func notTheSame(_ path: String) -> Problem {
        Problem(
            message: "O que já estava no HD não é igual ao original: \(ArchiveCheck.shown(path)). "
                + "Nada que já estava lá foi trocado. Comece outra cópia, com outro nome.")
    }

    static func different(_ path: String) -> Problem {
        Problem(message: "O que foi lido de volta do HD não é igual ao original: \(ArchiveCheck.shown(path)).", isDifferent: true)
    }

    /// It could not be opened on the disk: gone from there, or the disk is gone.
    static func missing(_ code: Int32, _ path: String) -> Problem {
        code == ENOENT || code == ELOOP ? different(path) : disk(code, path)
    }

    static func original(_ code: Int32, _ path: String) -> Problem {
        Problem(message: "Não foi possível ler \(ArchiveCheck.shown(path)): \(SystemMessage.describe(errno: code)).")
    }

    static func disk(_ code: Int32, _ path: String) -> Problem {
        switch code {
        case ENXIO, ENODEV, ENOENT, ENOTDIR, EBADF, ESTALE:
            Problem(message: "O HD foi desconectado, ou a cópia foi mexida por fora: \(ArchiveCheck.shown(path)).")
        case EEXIST:
            Problem(message: "Para o HD, dois itens da mesma pasta têm o mesmo nome: \(ArchiveCheck.shown(path)).")
        case EIO: Problem(message: "O HD deu erro em \(ArchiveCheck.shown(path)). Ele pode ter sido desconectado ou estar com defeito.", isFaulty: true)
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
        guard opened >= 0 else { throw ArchiveCopier.missing(errno, path) }
        if let last { close(last.descriptor) }
        last = (parent, opened)
        return opened
    }
}
