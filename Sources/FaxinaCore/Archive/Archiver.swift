import CryptoKit
import Darwin
import Foundation

/// A copy whose content was read back and matches the original.
public struct ArchiveCopy: Sendable, Equatable {
    public var id: String
    public var review: ArchiveReview
    /// Before the first byte was read: what changed after has to be looked at again.
    public var startedAt: Date
    public var finishedAt: Date
    /// Files and folders that arrived without some tag, icon or comment.
    public var withoutAttributes: Int
    /// Something the disk does not keep was left behind, even if it only appeared after
    /// the review. The original has to stay.
    public var isIncomplete: Bool
    /// Of the manifest, so that another one put in its place is noticed.
    public var manifestSHA256: String
    /// The copy is fine, but the history could not say so.
    public var historyProblem: String?
    /// How each file of the original was when it was read.
    var stamps: [String: ArchiveCopier.Stamp]

    public var manifestPath: String { review.destination + ArchiveManifest.suffix }
}

/// Copies files and folders to an external disk and checks every byte of their content.
/// Tags, comments and dates go along, but are not compared. It cannot take the original away.
public struct Archiver: Sendable {
    static let planID = "arquivar"

    private let config: Config
    private let history: HistoryStore
    private let home: URL
    private let inUse: InUseGuard
    private let volume: @Sendable (Int32) -> ArchiveVolume?
    private let hooks: ArchiveCopier.Hooks

    /// `config.protectedPaths` must be absolute.
    public init(
        config: Config, history: HistoryStore = HistoryStore(), inUse: InUseGuard = InUseGuard(),
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        volume: @escaping @Sendable (Int32) -> ArchiveVolume? = { ArchiveVolume.read($0) }
    ) {
        self.init(config: config, history: history, inUse: inUse, home: home, volume: volume, hooks: .init())
    }

    init(
        config: Config, history: HistoryStore, inUse: InUseGuard = InUseGuard(), home: URL,
        volume: @escaping @Sendable (Int32) -> ArchiveVolume?, hooks: ArchiveCopier.Hooks
    ) {
        self.config = config
        self.history = history
        self.home = home
        self.inUse = inUse
        self.volume = volume
        self.hooks = hooks
    }

    private var check: ArchiveCheck { ArchiveCheck(config: config, home: home, inUse: inUse, volume: volume) }

    /// Read only. Says what would be copied, and throws `ArchiveError` when it cannot be.
    public func review(_ request: ArchiveRequest) throws -> ArchiveReview { try check.review(request) }

    /// Copies what was confirmed, going on from an earlier copy when that is what was
    /// asked. `id` is the one a new copy gets. Until everything was read back and matches, the copy
    /// stays in a folder whose name says it is not finished. Nothing is ever removed:
    /// neither the original nor what an interrupted copy leaves on the disk.
    ///
    /// Throws `ArchiveError`. When the task is cancelled, `ArchiveError.stopped` if there is
    /// something on the disk, and `CancellationError` if nothing was written.
    public func copy(
        _ confirmed: ArchiveReview, id: String = UUID().uuidString, progress: @escaping @Sendable (ArchiveProgress) -> Void = { _ in }
    ) throws -> ArchiveCopy {
        let startedAt = Date()
        var review = try check.review(confirmed.request)
        guard review.volume.isSame(as: confirmed.volume) else {
            throw ArchiveError.refused("O disco não é mais o que foi conferido. Confira de novo.")
        }
        // Only the free space may differ from what was confirmed.
        let volume = review.volume
        review.volume = confirmed.volume
        guard review == confirmed else { throw ArchiveError.refused("O original mudou depois da conferência. Confira de novo.") }
        review.volume = volume

        let id = review.request.resuming ?? id
        var entry = HistoryEntry(
            date: startedAt, operationID: id, planID: Self.planID, ruleID: Self.planID, path: review.request.source,
            action: .archive, size: review.size, outcome: .started, detail: "para \(review.destination)")
        do {
            try history.append(entry)
        } catch {
            throw ArchiveError.refused("Não foi possível gravar o histórico, então nada foi copiado: \(error.localizedDescription)")
        }

        func end(_ outcome: HistoryEntry.Outcome, _ detail: String) throws {
            entry.date = Date()
            entry.outcome = outcome
            entry.detail = detail
            try history.append(entry)
        }

        var hasWritten = false
        do {
            let made = try Remover.withoutDownloads {
                try ArchiveFile.leavingAccessDates {
                    try copy(review, id: id, startedAt: startedAt, didWrite: { hasWritten = true }, progress)
                }
            }
            var finished = ArchiveCopy(
                id: id, review: review, startedAt: startedAt, finishedAt: Date(),
                withoutAttributes: made.copied.withoutAttributes,
                isIncomplete: review.isIncomplete || made.copied.isIncomplete, manifestSHA256: made.manifest,
                stamps: made.copied.stamps)
            do { try end(.done, "para \(review.destination)") } catch { finished.historyProblem = error.localizedDescription }
            return finished
        } catch let error as CancellationError {
            try? end(.failed, "Cópia cancelada. O original não foi tocado.")
            guard hasWritten else { throw error }
            throw ArchiveError.stopped(leftover: review.workFolder)
        } catch let unconfirmed as Unconfirmed {
            try? end(.failed, unconfirmed.message)
            throw ArchiveError.interrupted(unconfirmed.message, leftover: review.destination)
        } catch let error as ArchiveError {
            try? end(.failed, error.localizedDescription)
            throw error
        } catch {
            let message = (error as? ArchiveCopier.Problem)?.message ?? ArchiveCheck.describe(error, review.request.source)
            try? end(.failed, message)
            throw ArchiveError.interrupted(message, leftover: review.workFolder)
        }
    }

    private func copy(
        _ review: ArchiveReview, id: String, startedAt: Date, didWrite: () -> Void,
        _ progress: @escaping @Sendable (ArchiveProgress) -> Void
    ) throws -> (copied: ArchiveCopier.Copied, manifest: String) {
        let request = review.request
        let workName = request.name + ArchiveCheck.workSuffix
        let flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC
        let folder = open(request.folder, flags | O_NOFOLLOW_ANY)
        guard folder >= 0 else { throw ArchiveError.refused("Não foi possível abrir a pasta do HD.") }
        defer { close(folder) }
        // The disk may have been swapped between looking and opening.
        guard let now = volume(folder), now.isSame(as: review.volume) else {
            throw ArchiveError.refused("O disco não é mais o que foi conferido. Confira de novo.")
        }
        let isResuming = request.resuming != nil
        guard isResuming || mkdirat(folder, workName, S_IRWXU) == 0 else {
            if errno == EEXIST { throw ArchiveError.leftover(review.workFolder, id: nil) }
            throw ArchiveError.refused("Não foi possível gravar no HD: \(SystemMessage.describe(errno: errno)).")
        }
        didWrite()
        let work = openat(folder, workName, flags | O_NOFOLLOW)
        guard work >= 0 else { throw ArchiveCopier.disk(errno, workName) }
        defer { close(work) }
        if isResuming {
            guard ArchiveCheck.mark(on: work) == id else { throw ArchiveCopier.notTheSame(workName) }
        } else {
            ArchiveCheck.setMark(id, on: work)
        }

        let source = try ArchiveSource(path: request.source)
        guard source.identity == review.identity else { throw ArchiveCopier.changed(request.name) }
        let copier = ArchiveCopier(
            source: source, name: request.name, volume: review.volume, work: work, total: review.size, hooks: hooks,
            isResuming: isResuming, progress: progress)
        let copied = try copier.copy()
        try sync(review.volume, folder)

        hooks.willVerify()
        var done = review.size
        try ArchiveCopier.verify(copied.items, in: work, progress: { count, item in
            done += count
            progress(ArchiveProgress(phase: .verifying, done: done, total: review.size * 2, item: item))
        })
        try ArchiveCopier.compare(source, with: copied.items, stamps: copied.stamps, since: startedAt)

        let manifest = try writeManifest(
            ArchiveManifest(id: id, name: request.name, createdAt: startedAt, items: copied.items),
            named: request.name + ArchiveManifest.suffix, in: work, replacing: isResuming)
        hooks.willPublish()
        try Task.checkCancellation()
        try publish([request.name, request.name + ArchiveManifest.suffix], from: work, to: folder, review.volume)
        // Stays when the Finder left something of its own there.
        _ = unlinkat(folder, workName, AT_REMOVEDIR)
        do {
            try sync(review.volume, folder)
        } catch {
            throw Unconfirmed(
                message: "A cópia foi conferida e está no HD, mas o disco não confirmou que terminou de gravar. "
                    + "Religue o HD e veja se ela está lá.")
        }
        return (copied, manifest)
    }

    /// Everything was checked and has its name, and the disk failed after that.
    private struct Unconfirmed: Error { var message: String }

    /// Returns the digest of what was written, after reading it back.
    private func writeManifest(_ manifest: ArchiveManifest, named name: String, in work: Int32, replacing: Bool) throws -> String {
        let data = try manifest.encoded()
        // The earlier copy may have stopped after writing its own.
        let file = openat(
            work, name, O_RDWR | O_CREAT | (replacing ? O_TRUNC : O_EXCL) | O_NOFOLLOW | O_CLOEXEC, mode_t(0o644))
        guard file >= 0 else { throw ArchiveCopier.disk(errno, name) }
        defer { close(file) }
        do {
            try data.withUnsafeBytes { try ArchiveFile.write($0, to: file) }
            guard fsync(file) == 0 else { throw ArchiveCopier.disk(errno, name) }
            ArchiveFile.forget(file, size: Int64(data.count))
            let digest = ArchiveManifest.text(SHA256.hash(data: data))
            guard try ArchiveFile.digest(file, isDisk: true).sha == digest else { throw ArchiveCopier.different(name) }
            return digest
        } catch let failure as ArchiveFile.Failure {
            throw ArchiveCopier.disk(failure.code, name)
        }
    }

    /// The copy and its manifest get their names, or neither does.
    private func publish(_ names: [String], from work: Int32, to folder: Int32, _ volume: ArchiveVolume) throws {
        do {
            try ArchiveCheck.checkFree(names, in: folder, volume)
        } catch ArchiveError.nameTaken(let name) {
            throw taken(EEXIST, name)
        }
        for (index, name) in names.enumerated() {
            do {
                try publish(name, from: work, to: folder)
            } catch {
                for done in names[..<index].reversed() { try? publish(done, from: folder, to: work) }
                throw error
            }
        }
    }

    /// Never over another one.
    private func publish(_ name: String, from work: Int32, to folder: Int32) throws {
        if renameatx_np(work, name, folder, name, UInt32(RENAME_EXCL)) == 0 { return }
        // exFAT cannot promise it, so it is asked right before.
        guard errno == ENOTSUP || errno == EINVAL else { throw taken(errno, name) }
        var info = stat()
        guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT else { throw taken(EEXIST, name) }
        guard renameat(work, name, folder, name) == 0 else { throw taken(errno, name) }
    }

    private func taken(_ code: Int32, _ name: String) -> ArchiveCopier.Problem {
        guard code == EEXIST else { return ArchiveCopier.disk(code, name) }
        return ArchiveCopier.Problem(
            message: "Apareceu \(ArchiveCheck.shown(name)) no HD durante a cópia. O que foi copiado está inteiro, numa pasta ao lado.")
    }

    private func sync(_ volume: ArchiveVolume, _ folder: Int32) throws {
        let problem = hooks.sync(volume.path)
        guard problem == 0 else { throw ArchiveCopier.disk(problem, volume.name) }
        // The path may lead to another disk by now. The open folder does not.
        guard let now = self.volume(folder), now.isSame(as: volume) else { throw ArchiveCopier.disk(ENXIO, volume.name) }
    }
}
