import CryptoKit
import Darwin
import Foundation

/// The folder of a disk that holds an archive, kept open.
final class ArchivePlace {
    let descriptor: Int32
    let volume: ArchiveVolume

    /// `nil` when it cannot be opened, or is on a disk that `accepts` refuses.
    init?(_ path: String, volume: (Int32) -> ArchiveVolume?, accepts: (ArchiveVolume) -> Bool) {
        let opened = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard opened >= 0 else { return nil }
        guard let now = volume(opened), accepts(now) else {
            close(opened)
            return nil
        }
        descriptor = opened
        self.volume = now
    }

    deinit { close(descriptor) }

    /// Something has this name there. Throws when it cannot be told.
    func holds(_ name: String) throws -> Bool {
        var info = stat()
        if fstatat(descriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0 { return true }
        guard errno == ENOENT else { throw ArchiveCopier.disk(errno, name) }
        return false
    }

    /// The one written with the copy, and not another put in its place.
    func manifest(of id: String, named name: String, sha256: String) throws -> ArchiveManifest {
        let found = try Self.manifest(of: id, named: name, in: descriptor)
        guard found.sha256 == sha256 else { throw ArchiveCopier.different(name + ArchiveManifest.suffix) }
        return found.manifest
    }

    /// Whatever says it is of the copy `id`, in an open folder.
    static func manifest(
        of id: String, named name: String, in descriptor: Int32
    ) throws -> (manifest: ArchiveManifest, sha256: String) {
        let file = openat(
            descriptor, name + ArchiveManifest.suffix, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { throw ArchiveCopier.missing(errno, name + ArchiveManifest.suffix) }
        defer { close(file) }
        var data = Data()
        do {
            try ArchiveFile.read(file, isDisk: true) { data.append(contentsOf: $0) }
        } catch let failure as ArchiveFile.Failure {
            throw ArchiveCopier.disk(failure.code, name + ArchiveManifest.suffix)
        }
        guard let manifest = try? JSONDecoder().decode(ArchiveManifest.self, from: data), manifest.id == id,
            manifest.name == name
        else { throw ArchiveCopier.different(name + ArchiveManifest.suffix) }
        return (manifest, ArchiveManifest.text(SHA256.hash(data: data)))
    }
}
