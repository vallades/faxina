import CryptoKit
import Darwin
import Foundation

/// The original, after leaving its place.
public struct ArchiveRemoval: Sendable, Equatable {
    public var trashPath: String?
    /// It is in the Trash, but the history could not say so.
    public var historyProblem: String?
    /// It left its place, and what is in the Trash is not what was checked.
    public var doubt: String?
}

/// Moves to the Trash an original whose copy is on an external disk.
///
/// It trusts nothing from the time of the copy: the disk is read again from end to end,
/// and the original is compared again. One difference anywhere and everything stays.
/// Reading takes long, so how each thing was when it was read is kept, on both sides, and
/// all of it is looked at once more right before the move.
public struct ArchiveRemover: Sendable {
    struct Hooks: Sendable {
        /// After the disk was read, before the original is compared.
        var didVerify: @Sendable () -> Void = {}
        /// After everything was compared, right before the last look.
        var willMove: @Sendable () -> Void = {}
        /// After the last look, when the history says it started.
        var didStart: @Sendable () -> Void = {}
    }

    public let config: Config
    private let history: HistoryStore
    private let remover: Remover
    private let home: URL
    private let inUse: InUseGuard
    private let volume: @Sendable (Int32) -> ArchiveVolume?
    private let hooks: Hooks

    /// `config.protectedPaths` must be absolute.
    public init(
        config: Config, history: HistoryStore = HistoryStore(), trash: @escaping Remover.Trash = Remover.systemTrash,
        inUse: InUseGuard = InUseGuard(), home: URL = FileManager.default.homeDirectoryForCurrentUser,
        volume: @escaping @Sendable (Int32) -> ArchiveVolume? = { ArchiveVolume.read($0) }
    ) {
        self.init(config: config, history: history, trash: trash, inUse: inUse, home: home, volume: volume, hooks: Hooks())
    }

    init(
        config: Config, history: HistoryStore, trash: @escaping Remover.Trash, inUse: InUseGuard = InUseGuard(),
        home: URL, volume: @escaping @Sendable (Int32) -> ArchiveVolume?, hooks: Hooks
    ) {
        self.config = config
        self.history = history
        // Checking everything takes a while after the last question to the task.
        remover = Remover(trash: { url in
            try Task.checkCancellation()
            return try trash(url)
        })
        self.home = home
        self.inUse = inUse
        self.volume = volume
        self.hooks = hooks
    }

    /// Throws `ArchiveError` when the original stays, or `CancellationError` when the task
    /// is cancelled before the move.
    public func moveOriginalToTrash(
        _ copy: ArchiveCopy, progress: @escaping @Sendable (ArchiveProgress) -> Void = { _ in }
    ) throws -> ArchiveRemoval {
        let review = copy.review
        let source = review.request.source
        guard !copy.isIncomplete, !review.isIncomplete else {
            throw ArchiveError.refused("O HD não guardou tudo, então o original fica.")
        }
        let startedAt = Date()
        let item: ArchiveSource
        do {
            item = try Remover.withoutDownloads { try ArchiveFile.leavingAccessDates { try check(copy, progress) } }
        } catch let problem as ArchiveCopier.Problem {
            throw ArchiveError.refused(problem.message)
        } catch let error as RemoverError {
            throw ArchiveError.refused(ArchiveCheck.describe(error, source))
        } catch let error as GuardError {
            throw ArchiveError.refused(ArchiveCheck.describe(error, source))
        }
        try Task.checkCancellation()

        var entry = HistoryEntry(
            date: Date(), operationID: UUID().uuidString, planID: Archiver.planID, ruleID: Archiver.planID, path: source,
            action: .trash, size: review.size, outcome: .started, detail: "copiado para \(review.destination)")
        do {
            try history.append(entry)
        } catch {
            throw ArchiveError.refused("Não foi possível gravar o histórico, então o original fica: \(error.localizedDescription)")
        }

        hooks.didStart()

        do {
            // Before anything was read, by the dates of the disk of the original.
            let limit = startedAt.addingTimeInterval(-item.dateStep)
            let place = item.isFolder
                ? try remover.moveToTrash(source, expecting: item.identity, changedAfter: limit)
                : try moveFile(source, expecting: item.identity, changedAfter: limit)
            var removal = ArchiveRemoval(trashPath: place?.path)
            entry.date = Date()
            entry.outcome = .trashed
            entry.trashPath = place?.path
            do { try history.append(entry) } catch { removal.historyProblem = error.localizedDescription }
            return removal
        } catch RemoverError.failed(_, let detail, partial: true) {
            entry.date = Date()
            entry.outcome = .partial
            entry.detail = detail
            var removal = ArchiveRemoval(doubt: detail)
            do { try history.append(entry) } catch { removal.historyProblem = error.localizedDescription }
            return removal
        } catch let error as CancellationError {
            entry.date = Date()
            entry.outcome = .failed
            entry.detail = "Cancelado. O original ficou."
            try? history.append(entry)
            throw error
        } catch {
            entry.date = Date()
            entry.outcome = .failed
            if case RemoverError.failed(_, let detail, _) = error {
                entry.detail = "O original não foi movido: \(detail)."
            } else {
                entry.detail = ArchiveCheck.describe(error, source)
            }
            try? history.append(entry)
            throw ArchiveError.refused(entry.detail ?? "")
        }
    }

    private func moveFile(_ path: String, expecting: FileIdentity, changedAfter: Date) throws -> URL? {
        var info = stat()
        guard lstat(path, &info) == 0, OpenFolder.date(info.st_ctimespec) <= changedAfter else {
            throw RemoverError.changed(path)
        }
        return try remover.moveFileToTrash(path, expecting: expecting)
    }

    // MARK: - Looking again

    /// Returns the original as it was before anything was read.
    private func check(_ copy: ArchiveCopy, _ progress: (ArchiveProgress) -> Void) throws -> ArchiveSource {
        let review = copy.review
        try checkPlace(review.request.source)
        let item = try ArchiveSource(path: review.request.source)
        // The date changes when someone just looks at it. The content is compared below.
        guard item.identity.device == review.identity.device, item.identity.inode == review.identity.inode else {
            throw RemoverError.changed(item.path)
        }

        let folder = try open(copy)
        let written = try manifest(of: copy, in: folder)
        var done: Int64 = 0
        func advance(_ count: Int64, _ item: String) {
            done += count
            progress(ArchiveProgress(phase: .verifying, done: done, total: review.size * 2, item: item))
        }
        var there: [String: ArchiveCopier.Look] = [:]
        var here: [String: ArchiveCopier.Look] = [:]
        try ArchiveCopier.verify(
            written.items, in: folder.descriptor, isNew: false, saw: { there[$0] = $1 }, progress: advance)
        hooks.didVerify()
        try ArchiveCopier.compare(
            item, with: written.items, stamps: copy.stamps, since: copy.startedAt, saw: { here[$0] = $1 },
            progress: advance)

        hooks.willMove()
        // The last look, as close to the move as possible.
        try checkPlace(item.path)
        let again = try open(copy)
        _ = try manifest(of: copy, in: again)
        try ArchiveCopier.lookAgain(there, in: again.descriptor)
        try ArchiveCopier.lookAgain(here, at: item, named: review.request.name)
        return item
    }

    private func checkPlace(_ source: String) throws {
        let check = ArchiveCheck(config: config, home: home, inUse: inUse, volume: volume)
        let exclusions = FileExclusions(protectedPaths: config.protectedPaths, home: home)
        try check.checkSource(SafetyFS.split(source), exclusions)
        try check.checkInUse(source, toRemove: true)
    }

    private final class Folder {
        let descriptor: Int32
        init(_ descriptor: Int32) { self.descriptor = descriptor }
        deinit { close(descriptor) }
    }

    /// The folder of the disk, that has to be on the very disk of the copy.
    private func open(_ copy: ArchiveCopy) throws -> Folder {
        let gone = ArchiveError.refused("O HD da cópia não está ligado ao Mac, então o original fica.")
        let path = copy.review.request.folder
        let descriptor = Darwin.open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard descriptor >= 0 else { throw gone }
        let folder = Folder(descriptor)
        guard let now = volume(descriptor), now.isSame(as: copy.review.volume) else { throw gone }
        return folder
    }

    /// The one written with the copy, and not another put in its place.
    private func manifest(of copy: ArchiveCopy, in folder: Folder) throws -> ArchiveManifest {
        let name = copy.review.request.name + ArchiveManifest.suffix
        let file = openat(folder.descriptor, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { throw ArchiveCopier.different(name) }
        defer { close(file) }
        var data = Data()
        do {
            try ArchiveFile.read(file, isDisk: true) { data.append(contentsOf: $0) }
        } catch let failure as ArchiveFile.Failure {
            throw ArchiveCopier.disk(failure.code, name)
        }
        guard ArchiveManifest.text(SHA256.hash(data: data)) == copy.manifestSHA256,
            let manifest = try? JSONDecoder().decode(ArchiveManifest.self, from: data),
            manifest.id == copy.id, manifest.name == copy.review.request.name,
            !manifest.items.contains(where: { $0.isMissing == true || $0.isForkMissing == true })
        else { throw ArchiveCopier.different(name) }
        return manifest
    }
}
