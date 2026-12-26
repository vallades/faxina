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
    /// With `forDeletion`, also if something inside could not be deleted, which is
    /// better learned before half of the folder is gone.
    ///
    /// A file with several hard links is judged by its modification time: its change
    /// time also moves when a link is added or removed anywhere else, as package
    /// stores do all the time. Additions and renames inside the folder still show in
    /// the change time of the folder that holds them.
    public func inspect(
        _ path: String, expecting: FileIdentity, changedAfter: Date, forDeletion: Bool = false
    ) throws {
        try Self.withoutDownloads {
            try OpenFolder.with(path, expecting: expecting) { folder in
                try Self.examine(folder, changedAfter: changedAfter, forDeletion: forDeletion)
                try folder.verify(expecting)
            }
        }
    }

    /// Removes permanently, after checking everything again.
    public func delete(_ path: String, expecting: FileIdentity, changedAfter: Date? = nil) throws {
        try Self.withoutDownloads {
            try OpenFolder.with(path, expecting: expecting) { folder in
                // Nothing is removed until the whole tree was seen to be readable,
                // free of mounted volumes, unchanged and removable.
                try Self.examine(folder, changedAfter: changedAfter, forDeletion: true)
                try folder.verify(expecting)
                try folder.keepingParentDate { try remove(folder) }
            }
        }
    }

    /// Moves to the Trash, after checking everything again.
    public func moveToTrash(_ path: String, expecting: FileIdentity, changedAfter: Date? = nil) throws -> URL? {
        try Self.withoutDownloads {
            // Emptying the Trash must not reach into a mounted volume.
            try OpenFolder.with(path, expecting: expecting) {
                try Self.examine($0, changedAfter: changedAfter, forDeletion: false)
            }
        }
        // The closure takes a path: resolve it once more, as close to the call as possible.
        let destination = try OpenFolder.with(path, expecting: expecting) { folder in
            try folder.keepingParentDate {
                do {
                    return try trash(URL(fileURLWithPath: path, isDirectory: true))
                } catch let error as RemoverError {
                    throw error
                } catch let error as CancellationError {
                    throw error
                } catch {
                    throw RemoverError.failed(path: path, detail: SystemMessage.describe(error), partial: false)
                }
            }
        }
        // A folder swapped in at the last instant would show here. The Trash may
        // not be readable, and then there is nothing to compare.
        if let destination, case .success(let arrived) = SafetyFS.lstat(destination.path),
           arrived.id.device != expecting.device || arrived.id.inode != expecting.inode
        {
            throw RemoverError.failed(
                path: path, detail: "o que chegou à Lixeira não é a pasta conferida, confira lá", partial: true)
        }
        return destination
    }

    /// The same for one file, that has to be the very one `expecting` describes.
    public func moveFileToTrash(_ path: String, expecting: FileIdentity) throws -> URL? {
        let components = SafetyFS.split(path)
        guard path.hasPrefix("/"), !path.utf8.contains(0), components.count >= 2, !components.contains(".."),
            let name = components.last
        else { throw RemoverError.failed(path: path, detail: "caminho inválido", partial: false) }
        let parent = open(SafetyFS.join(components.dropLast()), O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard parent >= 0 else {
            if errno == ELOOP { throw RemoverError.symbolicLink(path) }
            throw RemoverError.failed(path: path, detail: SystemMessage.describe(errno: errno), partial: false)
        }
        defer { close(parent) }
        var info = stat()
        guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw RemoverError.changed(path) }
        guard info.st_mode & S_IFMT == S_IFREG else { throw RemoverError.symbolicLink(path) }
        guard try PathGuard.identity(of: URL(fileURLWithPath: path)) == expecting else { throw RemoverError.changed(path) }
        guard info.st_flags & Self.lockedFlags == 0 else {
            throw RemoverError.failed(path: path, detail: "está bloqueado no Finder", partial: false)
        }
        let destination: URL?
        do {
            destination = try trash(URL(fileURLWithPath: path, isDirectory: false))
        } catch let error as RemoverError {
            throw error
        } catch let error as CancellationError {
            throw error
        } catch {
            throw RemoverError.failed(path: path, detail: SystemMessage.describe(error), partial: false)
        }
        // On exFAT and FAT32 an empty file has no place of its own on the disk, and its
        // number changes with its name.
        if info.st_size > 0, let destination, case .success(let arrived) = SafetyFS.lstat(destination.path),
            arrived.id.device != expecting.device || arrived.id.inode != expecting.inode
        {
            throw RemoverError.failed(
                path: path, detail: "o que chegou à Lixeira não é o arquivo conferido, confira lá", partial: true)
        }
        return destination
    }

    /// Flags that stop a removal: locked in Finder, or append only.
    private static let lockedFlags = UInt32(UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND)

    private static func examine(_ folder: OpenFolder, changedAfter: Date?, forDeletion: Bool) throws {
        let path = folder.path
        func refuse(_ detail: String) -> RemoverError {
            .failed(path: path, detail: detail, partial: false)
        }
        /// Asks the system whether this entry could be removed. It takes into account
        /// the folder that holds it (locked, read only) and access control lists.
        func checkRemovable(_ info: stat, _ name: [CChar], in directory: Int32) throws {
            guard info.st_flags & lockedFlags == 0 else { throw refuse("há um item bloqueado dentro da pasta") }
            // ENOENT: gone since it was listed, nothing to remove.
            guard faccessat(directory, name, _DELETE_OK, AT_SYMLINK_NOFOLLOW) == 0 || errno == ENOENT else {
                throw refuse("sem permissão para remover a pasta ou algo dentro dela")
            }
        }

        if forDeletion {
            // The target too: emptying it and then failing to remove it is half a removal.
            var target = stat()
            guard fstat(folder.descriptor, &target) == 0 else { throw OpenFolder.error(errno, path) }
            try checkRemovable(target, folder.name, in: folder.parent)
        }
        try folder.walk(visit: { directory, entry, info in
            if let changedAfter {
                let shared = !OpenFolder.isDirectory(info) && info.st_nlink > 1
                let time = shared ? info.st_mtimespec : info.st_ctimespec
                if OpenFolder.date(time) > changedAfter { throw RemoverError.changed(path) }
            }
            if forDeletion { try checkRemovable(info, entry.name, in: directory) }
        })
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
    static func withoutDownloads<T>(_ body: () throws -> T) throws -> T {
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
