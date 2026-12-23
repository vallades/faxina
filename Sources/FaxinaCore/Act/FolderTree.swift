import Darwin
import Foundation

/// One entry as listed by its folder. The name keeps the bytes the kernel gave,
/// NUL included, so it is handed back unchanged.
struct FolderEntry {
    var name: [CChar]
    var inode: UInt64
}

/// A folder held open together with its parent, both reached without following a
/// single link. Everything below is addressed relative to a descriptor, never by
/// path, so swapping a path component for a link cannot redirect anything.
struct OpenFolder {
    let path: String
    let name: [CChar]
    let parent: Int32
    let descriptor: Int32
    let device: dev_t

    private static let flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC

    /// Runs `body` with the folder open, after checking that it still is the one
    /// `expected` describes.
    static func with<T>(
        _ path: String, expecting expected: FileIdentity, _ body: (OpenFolder) throws -> T
    ) throws -> T {
        // `..` would be resolved by the kernel, possibly to somewhere else entirely.
        // A first level folder is never something to act on.
        let components = SafetyFS.split(path)
        guard path.hasPrefix("/"), !path.utf8.contains(0),
              components.count >= 2, !components.contains("..")
        else { throw RemoverError.failed(path: path, detail: "caminho inválido", partial: false) }

        let parent = openWithoutLinks(Array(components.dropLast()))
        guard parent >= 0 else { throw error(errno, path) }
        defer { close(parent) }

        let name = Array(components[components.count - 1].utf8CString)
        var listed = stat()
        guard fstatat(parent, name, &listed, AT_SYMLINK_NOFOLLOW) == 0 else { throw error(errno, path) }
        guard isDirectory(listed) else { throw RemoverError.symbolicLink(path) }

        var above = stat()
        guard fstat(parent, &above) == 0 else { throw error(errno, path) }
        // Checked before the identity: a volume mounted on the folder changes both.
        guard listed.st_dev == above.st_dev else { throw RemoverError.mountedVolume(path) }
        guard matches(listed, expected) else { throw RemoverError.changed(path) }
        guard !isDataless(listed) else { throw error(EDEADLK, path) }

        let descriptor = openat(parent, name, flags | O_NOFOLLOW)
        guard descriptor >= 0 else { throw error(errno, path) }
        defer { close(descriptor) }

        let folder = OpenFolder(
            path: path, name: name, parent: parent, descriptor: descriptor, device: listed.st_dev)
        try folder.verify(expected)
        return try body(folder)
    }

    /// Throws unless the open folder is unchanged and still has its name in its parent.
    func verify(_ expected: FileIdentity) throws {
        var opened = stat()
        var listed = stat()
        guard fstat(descriptor, &opened) == 0,
              fstatat(parent, name, &listed, AT_SYMLINK_NOFOLLOW) == 0
        else { throw Self.error(errno, path) }
        guard Self.matches(opened, expected), Self.matches(listed, expected) else {
            throw RemoverError.changed(path)
        }
    }

    /// Runs `body`, which takes this folder out of its parent, and then gives the
    /// parent its modification date back. That date is how recent work is noticed:
    /// without this, cleaning a project would make it look active.
    func keepingParentDate<T>(_ body: () throws -> T) throws -> T {
        var before = stat()
        guard fstat(parent, &before) == 0 else { throw Self.error(errno, path) }
        defer {
            var now = stat()
            if fstatat(parent, name, &now, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT {
                // Failing only means the project waits to be cleaned again.
                let times = [timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)), before.st_mtimespec]
                _ = futimens(parent, times)
            }
        }
        return try body()
    }

    /// Depth first over everything inside, without recursion and with a fixed number
    /// of descriptors: going back up opens `..` and accepts it only when it is the
    /// very folder we came down from, so the walk cannot climb out of the target.
    ///
    /// `visit` receives every entry, with the folder that holds it, before the walk
    /// goes into it. `leave` receives every subfolder after its content, again with
    /// the folder that holds it. Stops at the first entry on another volume, not
    /// downloaded from iCloud, or unreadable.
    func walk(
        visit: (Int32, FolderEntry, stat) throws -> Void,
        leave: (Int32, FolderEntry, stat) throws -> Void = { _, _, _ in }
    ) throws {
        struct Level {
            var entry: FolderEntry
            var info: stat
            var pending: [FolderEntry]
        }

        var current = openat(descriptor, ".", Self.flags)
        guard current >= 0 else { throw Self.error(errno, path) }
        defer { close(current) }

        var top = stat()
        guard fstat(current, &top) == 0 else { throw Self.error(errno, path) }
        var levels = [
            Level(
                entry: FolderEntry(name: name, inode: UInt64(top.st_ino)), info: top,
                pending: try entries(of: current))
        ]

        while !levels.isEmpty {
            if let entry = levels[levels.count - 1].pending.popLast() {
                var info = stat()
                guard fstatat(current, entry.name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                    // Gone since it was listed: nothing left to look at or remove.
                    if errno == ENOENT { continue }
                    throw Self.error(errno, path)
                }
                guard info.st_dev == device else { throw RemoverError.mountedVolume(path) }
                guard !Self.isDataless(info) else { throw Self.error(EDEADLK, path) }
                try visit(current, entry, info)
                guard Self.isDirectory(info) else { continue }

                let child = openat(current, entry.name, Self.flags | O_NOFOLLOW)
                guard child >= 0 else { throw Self.error(errno, path) }
                var opened = stat()
                let status = fstat(child, &opened) == 0 ? 0 : errno
                guard status == 0, opened.st_dev == device, UInt64(opened.st_ino) == entry.inode else {
                    close(child)
                    if status != 0 { throw Self.error(status, path) }
                    throw opened.st_dev == device
                        ? RemoverError.changed(path) : RemoverError.mountedVolume(path)
                }
                close(current)
                current = child
                levels.append(Level(entry: entry, info: opened, pending: try entries(of: current)))
            } else {
                let finished = levels.removeLast()
                // The target itself: whoever called deals with it through `parent`.
                guard let above = levels.last else { return }

                let up = openat(current, "..", Self.flags | O_NOFOLLOW)
                guard up >= 0 else { throw Self.error(errno, path) }
                var info = stat()
                guard fstat(up, &info) == 0,
                      info.st_dev == above.info.st_dev, info.st_ino == above.info.st_ino
                else {
                    close(up)
                    throw RemoverError.changed(path)
                }
                close(current)
                current = up
                try leave(current, finished.entry, finished.info)
            }
        }
    }

    /// The whole listing at once, so that removing entries cannot make the stream
    /// skip any. Sorted backwards: `popLast` then goes in name order.
    private func entries(of directory: Int32) throws -> [FolderEntry] {
        let descriptor = openat(directory, ".", Self.flags)
        guard descriptor >= 0 else { throw Self.error(errno, path) }
        guard let stream = fdopendir(descriptor) else {
            let code = errno
            close(descriptor)
            throw Self.error(code, path)
        }
        defer { closedir(stream) }

        // Records are only as long as their name: read the fields, never the whole struct.
        let inodeOffset = MemoryLayout<dirent>.offset(of: \dirent.d_ino)!
        let lengthOffset = MemoryLayout<dirent>.offset(of: \dirent.d_namlen)!
        let nameOffset = MemoryLayout<dirent>.offset(of: \dirent.d_name)!
        let dot = CChar(UInt8(ascii: "."))

        var result: [FolderEntry] = []
        while true {
            errno = 0
            guard let record = readdir(stream) else {
                if errno != 0 { throw Self.error(errno, path) }
                break
            }
            let raw = UnsafeRawPointer(record)
            let length = Int(raw.loadUnaligned(fromByteOffset: lengthOffset, as: UInt16.self))
            var name = [CChar](repeating: 0, count: length + 1)
            name.withUnsafeMutableBytes {
                $0.copyMemory(from: UnsafeRawBufferPointer(start: raw + nameOffset, count: length))
            }
            // Following `..` would leave the folder.
            if name == [dot, 0] || name == [dot, dot, 0] { continue }
            result.append(
                FolderEntry(name: name, inode: raw.loadUnaligned(fromByteOffset: inodeOffset, as: UInt64.self)))
        }
        return result.sorted { $1.name.lexicographicallyPrecedes($0.name) }
    }

    /// Opens a folder refusing links anywhere on the way. A negative result sets `errno`.
    private static func openWithoutLinks(_ components: [String]) -> Int32 {
        let descriptor = open(SafetyFS.join(components), flags | O_NOFOLLOW_ANY)
        guard descriptor < 0, errno == ENAMETOOLONG else { return descriptor }

        // Longer than PATH_MAX: go down one component at a time.
        var current = open("/", flags)
        for component in components {
            guard current >= 0 else { break }
            let next = openat(current, component, flags | O_NOFOLLOW)
            let code = errno
            close(current)
            errno = code
            current = next
        }
        return current
    }

    static func isDirectory(_ info: stat) -> Bool {
        info.st_mode & S_IFMT == S_IFDIR
    }

    /// Content that only exists in iCloud: looking at it would download it.
    private static func isDataless(_ info: stat) -> Bool {
        info.st_flags & UInt32(SF_DATALESS) != 0
    }

    static func date(_ time: timespec) -> Date {
        // Same arithmetic as `PathGuard.identity`, so that equal times compare equal.
        Date(timeIntervalSince1970: TimeInterval(time.tv_sec) + TimeInterval(time.tv_nsec) / 1_000_000_000)
    }

    private static func matches(_ info: stat, _ expected: FileIdentity) -> Bool {
        UInt64(truncatingIfNeeded: info.st_dev) == expected.device
            && UInt64(info.st_ino) == expected.inode
            && date(info.st_ctimespec) == expected.changeTime
    }

    static func error(_ code: Int32, _ path: String) -> RemoverError {
        switch code {
        case ELOOP, ENOTDIR: .symbolicLink(path)
        case ENOENT: .changed(path)
        case ENOTEMPTY:
            .failed(path: path, detail: "apareceu conteúdo novo dentro da pasta", partial: false)
        case EBUSY: .failed(path: path, detail: "em uso pelo sistema", partial: false)
        default: .failed(path: path, detail: SystemMessage.describe(errno: code), partial: false)
        }
    }
}
