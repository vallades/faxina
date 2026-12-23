import Darwin
import Foundation

public enum RemoverError: Error, Equatable, Sendable, LocalizedError {
    /// The folder (or something in it) is not what the scan saw.
    case changed(String)
    case symbolicLink(String)
    case mountedVolume(String)
    /// `partial`: some of the content was already removed.
    case failed(path: String, detail: String, partial: Bool)

    public var errorDescription: String? {
        switch self {
        case .changed(let path): "Mudou desde o scan: \(path)"
        case .symbolicLink(let path): "O caminho passa por um link simbólico: \(path)"
        case .mountedVolume(let path): "Há um volume montado dentro: \(path)"
        case .failed(let path, let detail, _): "Falha em \(path): \(detail)"
        }
    }
}

/// The only code that takes folders off the disk.
///
/// The folder is opened once, refusing links, and everything inside is reached
/// relative to open descriptors. Links are removed or moved as links, never
/// followed, and another volume is never entered. Nothing is made writable to
/// get past a refusal from the system.
public struct Remover: Sendable {
    /// Returns where the item ended up, when known. Must throw rather than delete.
    public typealias Trash = @Sendable (URL) throws -> URL?

    public static let systemTrash: Trash = { url in
        var destination: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &destination)
        return destination as URL?
    }

    private let trash: Trash
    /// Test hook: called with the name of each entry right before it is removed.
    private let willRemove: @Sendable (String) -> Void

    public init(trash: @escaping Trash = Remover.systemTrash) {
        self.init(trash: trash, willRemove: { _ in })
    }

    init(trash: @escaping Trash, willRemove: @escaping @Sendable (String) -> Void) {
        self.trash = trash
        self.willRemove = willRemove
    }

    /// Read only. Walks without following links and throws if a volume is mounted
    /// inside, if anything changed after `changedAfter`, or if something cannot be read.
    ///
    /// A file with several hard links is judged by its modification time: its change
    /// time also moves when a link is added or removed anywhere else, as package
    /// stores do all the time. Additions and renames inside the folder still show in
    /// the change time of the folder that holds them.
    public func inspect(_ path: String, expecting: FileIdentity, changedAfter: Date) throws {
        try Self.withoutDownloads {
            try OpenFolder.with(path, expecting: expecting) { folder in
                try folder.walk(visit: { _, _, info in
                    let shared = !OpenFolder.isDirectory(info) && info.st_nlink > 1
                    let time = shared ? info.st_mtimespec : info.st_ctimespec
                    if OpenFolder.date(time) > changedAfter { throw RemoverError.changed(path) }
                })
                try folder.verify(expecting)
            }
        }
    }

    /// Removes permanently, after checking the identity again.
    public func delete(_ path: String, expecting: FileIdentity) throws {
        try Self.withoutDownloads {
            try OpenFolder.with(path, expecting: expecting) { folder in
                // Nothing is removed until the whole tree was seen to be readable and
                // free of mounted volumes.
                try folder.walk(visit: { _, _, _ in })
                try folder.verify(expecting)
                try remove(folder)
            }
        }
    }

    /// Moves to the Trash, after checking the identity again.
    public func moveToTrash(_ path: String, expecting: FileIdentity) throws -> URL? {
        try Self.withoutDownloads {
            // Emptying the Trash must not reach into a mounted volume.
            try OpenFolder.with(path, expecting: expecting) { try $0.walk(visit: { _, _, _ in }) }
            // The closure takes a path: resolve it once more, as close to the call as possible.
            try OpenFolder.with(path, expecting: expecting) { _ in }
        }
        do {
            return try trash(URL(fileURLWithPath: path, isDirectory: true))
        } catch let error as RemoverError {
            throw error
        } catch {
            throw RemoverError.failed(path: path, detail: SystemMessage.describe(error), partial: false)
        }
    }

    private func remove(_ folder: OpenFolder) throws {
        var removed = false

        /// `flag` is `AT_REMOVEDIR` for folders, which only goes through when empty.
        func unlink(_ name: [CChar], in directory: Int32, flag: Int32) throws {
            willRemove(name.withUnsafeBufferPointer { String(cString: $0.baseAddress!) })
            guard unlinkat(directory, name, flag) == 0 else {
                if errno == ENOENT { return }
                throw OpenFolder.error(errno, folder.path)
            }
            removed = true
        }

        /// The name must still lead to the folder that was emptied.
        func removeFolder(_ name: [CChar], was info: stat, in directory: Int32) throws {
            var now = stat()
            guard fstatat(directory, name, &now, AT_SYMLINK_NOFOLLOW) == 0 else {
                throw OpenFolder.error(errno, folder.path)
            }
            guard now.st_dev == info.st_dev else { throw RemoverError.mountedVolume(folder.path) }
            guard now.st_ino == info.st_ino else { throw RemoverError.changed(folder.path) }
            try unlink(name, in: directory, flag: AT_REMOVEDIR)
        }

        do {
            var target = stat()
            guard fstat(folder.descriptor, &target) == 0 else {
                throw OpenFolder.error(errno, folder.path)
            }
            try folder.walk(
                visit: { directory, entry, info in
                    guard !OpenFolder.isDirectory(info) else { return }
                    try unlink(entry.name, in: directory, flag: 0)
                },
                leave: { directory, entry, info in
                    try removeFolder(entry.name, was: info, in: directory)
                })
            try removeFolder(folder.name, was: target, in: folder.parent)
        } catch let error as RemoverError where removed {
            throw error.afterRemoving(folder.path)
        }
    }

    /// Listing an iCloud "dataless" folder would download it; fail with an error instead.
    private static func withoutDownloads<T>(_ body: () throws -> T) throws -> T {
        let policy = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
        setiopolicy_np(
            IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD,
            IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        defer { setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, max(policy, 0)) }
        return try body()
    }
}

extension RemoverError {
    /// The same failure, saying that part of the content is already gone.
    fileprivate func afterRemoving(_ path: String) -> RemoverError {
        let detail = switch self {
        case .changed: "o conteúdo mudou durante a remoção"
        case .symbolicLink: "surgiu um link simbólico durante a remoção"
        case .mountedVolume: "há um volume montado dentro"
        case .failed(_, let detail, _): detail
        }
        return .failed(path: path, detail: detail, partial: true)
    }
}
