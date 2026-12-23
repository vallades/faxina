import Foundation

/// Read-only POSIX helpers for the scanner. Nothing here follows a symbolic link
/// unless the function says so.
enum FileSystem {
    enum Kind {
        case directory, file, symbolicLink, other

        init(mode: mode_t) {
            switch mode & S_IFMT {
            case S_IFDIR: self = .directory
            case S_IFREG: self = .file
            case S_IFLNK: self = .symbolicLink
            default: self = .other
            }
        }
    }

    struct Entry {
        var name: String
        var kind: Kind
        /// Only filled when listing with `withModificationDates`.
        var modified: Date?
    }

    struct Listing {
        var entries: [Entry]
        /// Entries (or the rest of the directory) that could not be read.
        var errors: Int
    }

    enum ListError: Error {
        case vanished, unreadable
    }

    static func list(_ directory: String, withModificationDates: Bool = false) -> Result<Listing, ListError> {
        // Listing an iCloud "dataless" folder would download it; fail instead.
        let policy = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
        setiopolicy_np(
            IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD,
            IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        defer {
            setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, max(policy, 0))
        }

        guard let stream = opendir(directory) else {
            return .failure(errno == ENOENT || errno == ENOTDIR ? .vanished : .unreadable)
        }
        defer { closedir(stream) }
        let descriptor = dirfd(stream)
        var listing = Listing(entries: [], errors: 0)

        while true {
            errno = 0
            guard let pointer = readdir(stream) else {
                if errno != 0 { listing.errors += 1 }
                break
            }
            let length = Int(pointer.pointee.d_namlen)
            let name = withUnsafeBytes(of: &pointer.pointee.d_name) {
                String(decoding: $0.prefix(length), as: UTF8.self)
            }
            if name == "." || name == ".." { continue }

            var kind: Kind?
            switch Int32(pointer.pointee.d_type) {
            case DT_DIR: kind = .directory
            case DT_REG: kind = .file
            case DT_LNK: kind = .symbolicLink
            case DT_UNKNOWN: kind = nil
            default: kind = .other
            }

            var modified: Date?
            if kind == nil || (withModificationDates && kind != .directory) {
                var info = stat()
                guard fstatat(descriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                    if errno != ENOENT { listing.errors += 1 }
                    continue
                }
                kind = Kind(mode: info.st_mode)
                modified = Date(
                    timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)
                        + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000)
            }
            listing.entries.append(Entry(name: name, kind: kind ?? .other, modified: modified))
        }
        return .success(listing)
    }

    static func join(_ directory: String, _ name: String) -> String {
        directory.hasSuffix("/") ? directory + name : directory + "/" + name
    }

    static func parent(of path: String) -> String {
        (path as NSString).deletingLastPathComponent
    }

    /// Canonical absolute path with every symbolic link resolved.
    static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    static func exists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    static func modificationDate(_ path: String) -> Date? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return Date(
            timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)
                + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000)
    }

    /// Follows links on purpose: a dangling link is not a file.
    static func isFile(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && Kind(mode: info.st_mode) == .file
    }

    static func isDirectory(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && Kind(mode: info.st_mode) == .directory
    }
}
