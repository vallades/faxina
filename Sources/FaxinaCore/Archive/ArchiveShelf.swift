import Darwin
import Foundation

/// Goes back to what is already on a disk. Only reads.
public struct ArchiveShelf: Sendable {
    public enum Verdict: Sendable, Equatable {
        case matches
        /// What is on the disk is not what was copied.
        case differs(String)
        /// It is not where it was, or there is nothing to compare it with. Says nothing
        /// about how it is.
        case notFound(String)
        /// The disk is there and could not read it.
        case unreadable(String)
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
        guard let place = try open(record, on: mount) else { return .notFound(Self.moved) }
        do {
            if let missing = try missing(record, in: place) { return .notFound(missing) }
            let manifest = try place.manifest(of: record.id, named: record.name, sha256: sha)
            try Self.verify(manifest, in: place, total: record.size, progress)
            return .matches
        } catch let problem as ArchiveCopier.Problem {
            // A disk that went away also stops giving things back.
            guard isThere(place) else { throw ArchiveError.refused(problem.message) }
            if problem.isDifferent { return .differs(problem.message) }
            if problem.isFaulty { return .unreadable(problem.message) }
            throw ArchiveError.refused(problem.message)
        }
    }

    static func verify(
        _ manifest: ArchiveManifest, in place: ArchivePlace, total: Int64, _ progress: (ArchiveProgress) -> Void
    ) throws {
        var done: Int64 = 0
        try ArchiveFile.leavingAccessDates {
            try ArchiveCopier.verify(
                manifest.items, in: place.descriptor, isNew: false, skipsCompanions: !place.volume.isNative,
                progress: { count, item in
                    done += count
                    progress(ArchiveProgress(phase: .verifying, done: done, total: total, item: item))
                })
        }
    }

    private static let moved = "Não achei a cópia onde ela estava. Ela pode ter sido movida ou renomeada: isso não quer "
        + "dizer que esteja com defeito."

    /// What to say when there is nothing to compare, or nothing to compare it with.
    private func missing(_ record: ArchiveRecord, in place: ArchivePlace) throws -> String? {
        let list = record.name + ArchiveManifest.suffix
        let message: String
        if try !place.holds(record.name) {
            message = Self.moved
        } else if try !place.holds(list) {
            message = "A cópia está lá, mas \(ArchiveCheck.shown(list)), que fica ao lado dela, não está. Sem esse arquivo "
                + "não dá para conferir."
        } else {
            return nil
        }
        guard isThere(place) else { throw Self.unplugged(record) }
        return message
    }

    private func isThere(_ place: ArchivePlace) -> Bool { volume(place.descriptor)?.isSame(as: place.volume) == true }

    /// The copy as `ArchiveRemover` wants it, for an original that stayed on the Mac.
    /// Nothing is known of how the original was, so all of it will be read again.
    public func copy(of record: ArchiveRecord, on mount: String) throws -> ArchiveCopy {
        guard let sha = record.manifestSHA256, let finishedAt = record.finishedAt, !record.isIncomplete else {
            throw ArchiveError.refused("O HD não tem uma cópia completa, então o original fica.")
        }
        guard record.removedAt == nil else { throw ArchiveError.refused("O original já saiu do Mac.") }
        guard let place = try open(record, on: mount) else { throw ArchiveError.refused(Self.moved) }
        do {
            if let missing = try missing(record, in: place) { throw ArchiveError.refused(missing) }
        } catch let problem as ArchiveCopier.Problem {
            throw ArchiveError.refused(problem.message)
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
        // Another disk, or the one with the copy, may have taken the name of the disk where
        // the original was.
        guard source.identity.device != place.volume.device, ArchiveVolume.uuid(of: record.source) == record.sourceDiskUUID
        else {
            throw ArchiveError.refused(
                "O que está agora em \(DisplayText.printable(record.source)) é de outro disco, e não o original.")
        }
        let folder = Self.folder(of: record, on: mount)
        let review = ArchiveReview(
            request: ArchiveRequest(source: record.source, folder: folder, name: record.name),
            isFolder: source.isFolder, files: record.files, folders: 0, links: 0, size: record.size, volume: place.volume,
            outsideLinks: [], outsideLinkCount: 0, losses: [], lossCount: 0, identity: source.identity,
            sourceDiskUUID: record.sourceDiskUUID)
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

    /// Which of the disks with the right identifier has it: a cloned disk has the same one.
    public static func mount(of record: ArchiveRecord, among mounts: [String]) -> String? {
        mounts.first { mount in
            var info = stat()
            let folder = folder(of: record, on: mount) + "/" + record.name
            return lstat(folder, &info) == 0 || lstat(folder + ArchiveCheck.workSuffix, &info) == 0
        } ?? mounts.first
    }

    private static func unplugged(_ record: ArchiveRecord) -> ArchiveError {
        .refused("O HD “\(DisplayText.printable(record.diskName))” não está ligado ao Mac.")
    }

    static func folder(of record: ArchiveRecord, on mount: String) -> String {
        SafetyFS.join(SafetyFS.split(mount) + SafetyFS.split(record.folder))
    }

    /// Throws when the disk is not there. `nil` when the disk is, and the folder is not.
    func open(_ record: ArchiveRecord, on mount: String) throws -> ArchivePlace? {
        guard let uuid = record.diskUUID, !SafetyFS.split(record.folder).contains(".."),
            let disk = ArchivePlace(mount, volume: volume, accepts: { $0.uuid == uuid })
        else { throw Self.unplugged(record) }
        let folder = Self.folder(of: record, on: mount)
        if let place = ArchivePlace(folder, volume: volume, accepts: { $0.isSame(as: disk.volume) }) { return place }
        var info = stat()
        guard lstat(folder, &info) != 0, errno == ENOENT || errno == ENOTDIR else {
            throw ArchiveError.refused("Não foi possível abrir a pasta da cópia no HD.")
        }
        guard isThere(disk) else { throw Self.unplugged(record) }
        return nil
    }
}

extension ArchiveVolume {
    /// The disks connected now: where the ones with each identifier are.
    public static func connected() -> [String: [String]] {
        var found: [String: [String]] = [:]
        for url in TrashScanner.mountedVolumes() {
            if let uuid = uuid(of: url.path) { found[uuid, default: []].append(url.path) }
        }
        return found
    }
}
