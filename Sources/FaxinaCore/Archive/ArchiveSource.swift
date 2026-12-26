import Darwin
import Foundation

/// The file or folder to archive, read without following a single link.
struct ArchiveSource {
    struct Entry {
        /// Open folder that holds it.
        var directory: Int32
        var name: [CChar]
        /// Path inside the item. Empty for the item itself.
        var relative: String
        var info: stat

        var kind: ArchiveManifest.Kind? {
            switch info.st_mode & S_IFMT {
            case S_IFREG: .file
            case S_IFDIR: .folder
            case S_IFLNK: .link
            default: nil
            }
        }
    }

    let path: String
    let identity: FileIdentity
    let isFolder: Bool
    /// The disk notes every change of a file on a date nobody can put back.
    let notesChanges: Bool
    /// Seconds that a change may seem older than it is.
    let dateStep: TimeInterval

    /// Longest path from the folder that receives the copy: what is opened by path must
    /// fit in `PATH_MAX`.
    static let longestPath = 1000

    init(path: String) throws {
        self.path = path
        identity = try PathGuard.identity(of: URL(fileURLWithPath: path))
        guard case .success(let info) = SafetyFS.lstat(path) else { throw RemoverError.changed(path) }
        guard !info.isSymbolicLink else { throw RemoverError.symbolicLink(path) }
        isFolder = info.isDirectory
        var system = statfs()
        guard statfs(path, &system) == 0 else { throw RemoverError.changed(path) }
        let format = withUnsafeBytes(of: &system.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        notesChanges = ["apfs", "hfs"].contains(format)
        dateStep = format == "apfs" ? 0 : 2
    }

    /// The item first, then everything inside, in the same order every time.
    /// `leave` receives each folder after its content, the item last.
    func walk(visit: (Entry) throws -> Void, leave: (Entry) throws -> Void = { _ in }) throws {
        guard isFolder else { return try walkFile(visit) }
        try OpenFolder.with(path, expecting: identity) { folder in
            var top = stat()
            guard fstat(folder.descriptor, &top) == 0 else { throw OpenFolder.error(errno, path) }
            let item = Entry(directory: folder.parent, name: folder.name, relative: "", info: top)
            try visit(item)
            var above: [String] = []
            try folder.walk(
                visit: { directory, listed, info in
                    try Task.checkCancellation()
                    let name = try Self.text(listed.name, in: path)
                    let relative = (above + [name]).joined(separator: "/")
                    try visit(Entry(directory: directory, name: listed.name, relative: relative, info: info))
                    if OpenFolder.isDirectory(info) { above.append(name) }
                },
                leave: { directory, listed, info in
                    let relative = above.joined(separator: "/")
                    above.removeLast()
                    try leave(Entry(directory: directory, name: listed.name, relative: relative, info: info))
                })
            try leave(item)
            try folder.verify(identity)
        }
    }

    private func walkFile(_ visit: (Entry) throws -> Void) throws {
        let components = SafetyFS.split(path)
        guard let last = components.last, !components.contains("..") else { throw RemoverError.changed(path) }
        let parent = open(SafetyFS.join(components.dropLast()), O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard parent >= 0 else { throw OpenFolder.error(errno, path) }
        defer { close(parent) }
        let name = Array(last.utf8CString)
        var info = stat()
        guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw OpenFolder.error(errno, path) }
        guard UInt64(truncatingIfNeeded: info.st_dev) == identity.device, UInt64(info.st_ino) == identity.inode else {
            throw RemoverError.changed(path)
        }
        guard info.st_flags & UInt32(SF_DATALESS) == 0 else { throw OpenFolder.error(EDEADLK, path) }
        try visit(Entry(directory: parent, name: name, relative: "", info: info))
    }

    /// Repairing a name that is not text would point to something else.
    private static func text(_ name: [CChar], in path: String) throws -> String {
        let bytes = name.dropLast().map { UInt8(bitPattern: $0) }
        let text = String(decoding: bytes, as: UTF8.self)
        guard text.utf8.elementsEqual(bytes) else {
            throw RemoverError.failed(path: path, detail: "há um item com nome ilegível", partial: false)
        }
        return text
    }
}
