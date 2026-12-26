import Darwin
import Foundation

/// Goes back to what is already on a disk. Only reads.
public struct ArchiveShelf: Sendable {
    public enum Verdict: Sendable, Equatable {
        case matches
        /// What is on the disk is not what was copied.
        case differs(String)
    }

    private let volume: @Sendable (Int32) -> ArchiveVolume?

    public init(volume: @escaping @Sendable (Int32) -> ArchiveVolume? = { ArchiveVolume.read($0) }) {
        self.volume = volume
    }

    /// Reads all of it and compares with its manifest. `mount`: where the disk is now.
    ///
    /// Throws `ArchiveError` when it could not be told, or `CancellationError`.
    public func verify(
        _ record: ArchiveRecord, on mount: String, progress: @escaping @Sendable (ArchiveProgress) -> Void = { _ in }
    ) throws -> Verdict {
        guard let sha = record.manifestSHA256, record.finishedAt != nil else {
            throw ArchiveError.refused("Esta cópia não terminou, então não há o que conferir.")
        }
        let place: ArchivePlace
        switch try open(record, on: mount) {
        case .success(let found): place = found
        case .failure(let problem): return .differs(problem.message)
        }
        do {
            let manifest = try place.manifest(of: record.id, named: record.name, sha256: sha)
            var done: Int64 = 0
            try ArchiveFile.leavingAccessDates {
                try ArchiveCopier.verify(manifest.items, in: place.descriptor) { count, item in
                    done += count
                    progress(ArchiveProgress(phase: .verifying, done: done, total: record.size, item: item))
                }
            }
            return .matches
        } catch let problem as ArchiveCopier.Problem {
            // A disk that went away also stops giving things back.
            guard problem.isDifferent, volume(place.descriptor)?.isSame(as: place.volume) == true else {
                throw ArchiveError.refused(problem.message)
            }
            return .differs(problem.message)
        }
    }

    /// The copy as `ArchiveRemover` wants it, for an original that stayed on the Mac.
    /// Nothing is known of how the original was, so all of it will be read again.
    public func copy(of record: ArchiveRecord, on mount: String) throws -> ArchiveCopy {
        guard let sha = record.manifestSHA256, let finishedAt = record.finishedAt, !record.isIncomplete else {
            throw ArchiveError.refused("O HD não tem uma cópia completa, então o original fica.")
        }
        guard record.removedAt == nil else { throw ArchiveError.refused("O original já saiu do Mac.") }
        let place: ArchivePlace
        switch try open(record, on: mount) {
        case .success(let found): place = found
        case .failure(let problem): throw ArchiveError.refused(problem.message)
        }
        guard place.volume.isExternal, !place.volume.isDiskImage else {
            throw ArchiveError.refused("A cópia não está num HD externo, então o original fica.")
        }
        let source: ArchiveSource
        do {
            source = try ArchiveSource(path: record.source)
        } catch {
            throw ArchiveError.refused("O original não está mais em \(DisplayText.printable(record.source)).")
        }
        let folder = Self.folder(of: record, on: mount)
        let review = ArchiveReview(
            request: ArchiveRequest(source: record.source, folder: folder, name: record.name),
            isFolder: source.isFolder, files: record.files, folders: 0, links: 0, size: record.size, volume: place.volume,
            outsideLinks: [], outsideLinkCount: 0, losses: [], lossCount: 0, identity: source.identity)
        return ArchiveCopy(
            id: record.id, review: review, startedAt: record.startedAt, finishedAt: finishedAt, withoutAttributes: 0,
            isIncomplete: false, manifestSHA256: sha, stamps: [:])
    }

    /// What it takes to go on with a copy that did not end.
    public func request(toResume record: ArchiveRecord, on mount: String) -> ArchiveRequest {
        ArchiveRequest(
            source: record.source, folder: Self.folder(of: record, on: mount), name: record.name, resuming: record.id)
    }

    // MARK: - Finding it

    static func folder(of record: ArchiveRecord, on mount: String) -> String {
        SafetyFS.join(SafetyFS.split(mount) + SafetyFS.split(record.folder))
    }

    /// Throws when the disk is not there. Fails when the disk is, and the folder is not.
    private func open(_ record: ArchiveRecord, on mount: String) throws -> Result<ArchivePlace, ArchiveCopier.Problem> {
        guard let uuid = record.diskUUID, !SafetyFS.split(record.folder).contains(".."),
            let disk = ArchivePlace(mount, volume: volume, accepts: { $0.uuid == uuid })
        else { throw ArchiveError.refused("O HD “\(DisplayText.printable(record.diskName))” não está ligado ao Mac.") }
        let folder = Self.folder(of: record, on: mount)
        if let place = ArchivePlace(folder, volume: volume, accepts: { $0.isSame(as: disk.volume) }) {
            return .success(place)
        }
        var info = stat()
        guard lstat(folder, &info) != 0, errno == ENOENT || errno == ENOTDIR else {
            throw ArchiveError.refused("Não foi possível abrir a pasta da cópia no HD.")
        }
        return .failure(ArchiveCopier.Problem(message: "A pasta da cópia não está mais no HD.", isDifferent: true))
    }
}

extension ArchiveVolume {
    /// The disks connected now: where each one is, by its identifier.
    public static func connected() -> [String: String] {
        let keys: Set<URLResourceKey> = [.volumeUUIDStringKey]
        var found: [String: String] = [:]
        for url in TrashScanner.mountedVolumes() {
            if let uuid = try? url.resourceValues(forKeys: keys).volumeUUIDString { found[uuid] = url.path }
        }
        return found
    }
}
