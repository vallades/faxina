import CoreServices
import Darwin
import Foundation
import UniformTypeIdentifiers

public enum FileKind: String, CaseIterable, Sendable {
    case video, image, audio, archive, installer, document, other

    public static func of(_ path: String) -> FileKind {
        let name = (path as NSString).pathExtension.lowercased()
        if ["dmg", "pkg", "mpkg", "iso", "xip", "ipsw"].contains(name) { return .installer }
        guard let type = UTType(filenameExtension: name) else { return .other }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .archive) { return .archive }
        if type.conforms(to: .compositeContent) || type.conforms(to: .text)
            || type.conforms(to: .spreadsheet) || type.conforms(to: .presentation)
        {
            return .document
        }
        return .other
    }
}

/// A personal file, as the scan saw it.
public struct FoundFile: Sendable, Equatable, Identifiable {
    public var path: String
    /// Space taken on disk.
    public var size: Int64
    /// The length of the content, used to tell whether it changed.
    public var length: Int64
    public var modified: Date
    /// From Spotlight. `nil` when the system does not know.
    public var lastUsed: Date?
    public var kind: FileKind
    public var device: UInt64
    public var inode: UInt64
    /// A clone or hard link: removing it may free less than `size`.
    public var sharesSpace: Bool
    /// The same in every full clone, which occupies the space once. 0 when not a clone.
    public var cloneID: UInt64 = 0

    public var id: String { path }

    /// The latest sign that someone cares about it: many programs change a file
    /// without the system counting it as opened.
    public var lastActivity: Date { max(lastUsed ?? modified, modified) }

    var identity: SafetyFS.ID { SafetyFS.ID(device: device, inode: inode) }

    /// Both names lead to the same blocks: a hard link or a full clone.
    public func sharesStorage(with other: FoundFile) -> Bool {
        device == other.device && (inode == other.inode || (cloneID != 0 && cloneID == other.cloneID))
    }

    /// The same file with the same content, even if it was opened or cloned meanwhile.
    public func isUnchanged(from other: FoundFile) -> Bool {
        identity == other.identity && length == other.length && modified == other.modified
    }

    /// The path still leads to it, with the same content.
    public var isStillThere: Bool {
        var info = stat()
        return lstat(path, &info) == 0 && matches(info)
    }

    /// Still the very file the scan saw, with nothing written to it since.
    func matches(_ info: stat) -> Bool {
        info.st_mode & S_IFMT == S_IFREG && isSame(info) && info.st_size == length
            && FileScanner.date(info.st_mtimespec) == modified
    }

    func isSame(_ info: stat) -> Bool {
        UInt64(truncatingIfNeeded: info.st_dev) == device && UInt64(info.st_ino) == inode
    }

    /// Space the files take together, with each shared block counted once.
    public static func space(of files: [FoundFile]) -> Int64 {
        var seenClones = Set<SafetyFS.ID>()
        var seenFiles = Set<SafetyFS.ID>()
        return files.reduce(0) { total, file in
            guard seenFiles.insert(file.identity).inserted else { return total }
            if file.cloneID != 0,
                !seenClones.insert(SafetyFS.ID(device: file.device, inode: file.cloneID)).inserted
            {
                return total
            }
            return total + file.size
        }
    }
}

public struct FileScanResult: Sendable, Equatable {
    /// Largest first.
    public var files: [FoundFile]
    public var filesRead: Int
    /// Folders that could not be listed, for lack of permission or otherwise.
    public var unreadable: [String]
    /// Chosen folders that were left out entirely, and why.
    public var refusedRoots: [Refusal]
}

extension Config {
    /// The same configuration, with personal files looked for only in `folder`.
    /// Throws when it is a link to the whole home folder or to the system.
    public func lookingForFiles(in folder: URL, home: URL) throws -> Config {
        var config = self
        // The physical path: a link in it would be refused at the moment of moving.
        let physical = SafetyFS.canonical(SafetyFS.split(folder.path))
        let root = SafetyFS.join(physical)
        guard SafetyFS.folded(physical) != SafetyFS.folded(SafetyFS.canonical(SafetyFS.split(home.path))),
            (try? ConfigStore.validateFileRoots([root], home: home)) != nil
        else { throw ConfigError.misleadingFolder(folder.path) }
        config.fileRoots = [root]
        return config
    }
}

/// Looks for large files. Read only: this type cannot remove anything.
public struct FileScanner: Sendable {
    public let config: Config
    public let minimumSize: Int64
    let home: URL

    /// `config.fileRoots` and `config.protectedPaths` must be absolute.
    public init(config: Config, minimumSize: Int64 = 50_000_000) {
        self.init(config: config, minimumSize: minimumSize, home: FileManager.default.homeDirectoryForCurrentUser)
    }

    public init(config: Config, minimumSize: Int64, home: URL) {
        self.config = config
        self.minimumSize = minimumSize
        self.home = home
    }

    /// Throws `CancellationError` when the task is cancelled.
    public func scan(progress: (@Sendable (String) -> Void)? = nil) async throws -> FileScanResult {
        try Remover.withoutDownloads { try walk(progress: progress) }
    }

    /// `length` keeps only the files with exactly that many bytes. The caller turns
    /// downloads off.
    func walk(length: Int64? = nil, progress: (@Sendable (String) -> Void)?) throws -> FileScanResult {
        let exclusions = FileExclusions(protectedPaths: config.protectedPaths, home: home)
        var result = FileScanResult(files: [], filesRead: 0, unreadable: [], refusedRoots: [])
        var pending: [(components: [String], device: Int32)] = []
        for root in config.fileRoots ?? [] {
            // The physical path: the walk below refuses any link in it.
            let components = SafetyFS.canonical(SafetyFS.split(root))
            var info = stat()
            if let reason = exclusions.reason(downTo: components) {
                result.refusedRoots.append(Refusal(path: root, reason: reason))
            } else if lstat(SafetyFS.join(components), &info) == 0 {
                pending.append((components, info.st_dev))
            } else {
                // Such as one in a disk that is not connected.
                result.refusedRoots.append(Refusal(path: root, reason: "não foi encontrada"))
            }
        }

        var visited = Set<SafetyFS.ID>()
        var folders = 0
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 256 * 1024, alignment: 8)
        defer { buffer.deallocate() }

        while let (components, device) = pending.popLast() {
            try Task.checkCancellation()
            let path = SafetyFS.join(components)
            let descriptor = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
            guard descriptor >= 0 else {
                result.unreadable.append(path)
                continue
            }
            defer { close(descriptor) }
            var opened = stat()
            // Never into another volume, nor twice into the same folder (roots may nest).
            guard fstat(descriptor, &opened) == 0, opened.st_dev == device,
                visited.insert(
                    SafetyFS.ID(device: UInt64(truncatingIfNeeded: opened.st_dev), inode: UInt64(opened.st_ino))
                ).inserted
            else { continue }

            folders += 1
            if folders.isMultiple(of: 200) { progress?(path) }

            let listed = AttributeReader.forEachEntry(of: descriptor, buffer: buffer) { entry in
                if entry.isDirectory {
                    let child = components + [entry.name]
                    if exclusions.reason(folder: child) == nil { pending.append((child, device)) }
                } else if entry.type == VREG.rawValue {
                    result.filesRead += 1
                    guard entry.allocated >= minimumSize,
                        let file = Self.describe(
                            components + [entry.name], entry: entry, exclusions: exclusions, length: length)
                    else { return }
                    result.files.append(file)
                }
            }
            if !listed { result.unreadable.append(path) }
        }

        result.files.sort { $0.size != $1.size ? $0.size > $1.size : $0.path < $1.path }
        return result
    }

    static func describe(
        _ components: [String], entry: EntryAttributes, exclusions: FileExclusions, length: Int64? = nil
    ) -> FoundFile? {
        let path = SafetyFS.join(components)
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
            length == nil || info.st_size == length,
            !(components.last ?? "").hasPrefix("."),
            info.st_flags & UInt32(UF_HIDDEN | SF_DATALESS) == 0,
            !exclusions.isProtected(
                components,
                id: SafetyFS.ID(device: UInt64(truncatingIfNeeded: info.st_dev), inode: UInt64(info.st_ino)))
        else { return nil }

        let lastUsed = MDItemCreate(nil, path as CFString)
            .flatMap { MDItemCopyAttribute($0, kMDItemLastUsedDate) as? Date }
        return FoundFile(
            path: path, size: entry.allocated, length: info.st_size, modified: Self.date(info.st_mtimespec),
            lastUsed: lastUsed, kind: FileKind.of(path),
            device: UInt64(truncatingIfNeeded: info.st_dev), inode: UInt64(info.st_ino),
            sharesSpace: info.st_nlink > 1 || (entry.cloneID != 0 && entry.privateSize < entry.allocated),
            cloneID: entry.extendedFlags & UInt64(EF_SHARES_ALL_BLOCKS) != 0 ? entry.cloneID : 0)
    }

    static func date(_ time: timespec) -> Date {
        Date(timeIntervalSince1970: TimeInterval(time.tv_sec) + TimeInterval(time.tv_nsec) / 1_000_000_000)
    }
}
