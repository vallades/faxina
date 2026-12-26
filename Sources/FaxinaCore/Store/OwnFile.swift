import Foundation

/// A small file that only Faxina writes, in its own folder. Never read or written through
/// a link.
struct OwnFile: Sendable {
    /// What is wrong with it, to be shown.
    struct Problem: Error { var detail: String }

    static let unknown = Problem(detail: "o conteúdo não é o que a Faxina grava")

    let url: URL
    let largest: Int

    /// `nil` when there is no file.
    func load() throws -> Data? {
        guard try check() else { return nil }
        // Not blocked by a pipe, nor taken elsewhere by a link put there after the check.
        let file = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { throw Problem(detail: SystemMessage.describe(errno: errno)) }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        let data: Data
        do {
            data = try handle.read(upToCount: largest + 1) ?? Data()
        } catch {
            throw Problem(detail: SystemMessage.describe(error))
        }
        guard data.count <= largest else { throw Self.unknown }
        return data
    }

    /// Replaces the whole file at once. Whoever could not read it must not call this.
    func save(_ data: Data) throws {
        _ = try check()
        guard data.count <= largest else { throw Problem(detail: "a lista ficou grande demais") }
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            // Renamed over the name: whatever is there by then is replaced, never written through.
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            throw Problem(detail: SystemMessage.describe(error))
        }
    }

    /// Whether there is a file. Throws when what is there is not a plain one.
    private func check() throws -> Bool {
        var info = stat()
        if lstat(url.deletingLastPathComponent().path, &info) == 0, info.st_mode & S_IFMT != S_IFDIR {
            throw Problem(detail: "a pasta é um link simbólico ou não é uma pasta")
        }
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return false }
            throw Problem(detail: SystemMessage.describe(errno: errno))
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
            throw Problem(detail: "não é um arquivo comum (link simbólico ou hard link)")
        }
        return true
    }
}
