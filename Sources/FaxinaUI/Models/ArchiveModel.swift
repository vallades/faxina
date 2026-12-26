import FaxinaCore
import Foundation
import Observation

/// Sending a file or folder to an external disk: choose, check, copy, and only then,
/// with another confirmation, let the original go to the Trash.
@MainActor @Observable
public final class ArchiveModel {
    public enum Phase: Equatable {
        case choosing
        case checking
        /// The first question: nothing was written yet.
        case confirming(ArchiveReview)
        case copying(ArchiveReview)
        /// The copy is on the disk and matches. The original is where it was.
        case copied(ArchiveCopy)
        /// The second question.
        case confirmingRemoval(ArchiveCopy)
        case removing(ArchiveCopy)
        case removed(ArchiveCopy, ArchiveRemoval)
        /// The copy stopped halfway. The original is where it was.
        /// `leftover`: where on the disk is what was written.
        case stopped(ArchiveReview, reason: String?, leftover: String)
        /// What was archived before.
        case list
        case verifying(ArchiveRecord)
    }

    public private(set) var phase: Phase = .choosing
    public private(set) var source: URL?
    public private(set) var folder: URL?
    public var name = ""
    public private(set) var progress: ArchiveProgress?
    public private(set) var isStopping = false
    public var errorMessage: String?
    /// The way out of the last refusal is in the settings.
    public private(set) var needsSettings = false
    /// The last refusal was because of an earlier copy, that can go on.
    public private(set) var unfinished: ArchiveRequest?
    /// The newest first.
    public private(set) var records: [ArchiveRecord] = []
    /// Where the disks that are connected are, by their identifier.
    public private(set) var disks: [String: [String]] = [:]
    /// Said in the list after an answer that is not a problem.
    public private(set) var notice: String?

    /// Something is being removed on another screen: only one acts at a time.
    var isBlocked: () -> Bool = { false }
    /// The original left its place.
    var onMoved: (_ path: String) -> Void = { _ in }

    private let environment: AppEnvironment
    private var stopWork: (() -> Void)?
    /// Changes whenever what is running stops mattering.
    private var generation = 0
    /// Where a removal that does not happen goes back to.
    private var removalStart: Phase = .choosing
    /// The same, for a check that is given up.
    private var reviewStart: Phase = .choosing

    public init(environment: AppEnvironment = .live) {
        self.environment = environment
    }

    public var isCopying: Bool { if case .copying = phase { true } else { false } }
    /// While true, the original may be on its way to the Trash.
    public var isRemoving: Bool { if case .removing = phase { true } else { false } }
    private var isWorking: Bool { isCopying || isRemoving }
    private var isVerifying: Bool { if case .verifying = phase { true } else { false } }
    /// Of the last copy.
    private var copyID: String?

    // MARK: - Choice

    public func choose(source url: URL) {
        guard case .choosing = phase else { return }
        // Until the person writes another one, the name follows the original.
        if name.isEmpty || name == source?.lastPathComponent { name = url.lastPathComponent }
        source = url
        clearError()
    }

    public func choose(folder url: URL) {
        guard case .choosing = phase else { return }
        folder = url
        clearError()
    }

    public var canReview: Bool { source != nil && folder != nil && !name.isEmpty }

    private func clearError() {
        errorMessage = nil
        needsSettings = false
        unfinished = nil
        notice = nil
    }

    // MARK: - Check and copy

    public func review() async {
        guard case .choosing = phase, let source, let folder, canReview else { return }
        await review(ArchiveRequest(source: source.path, folder: folder.path, name: name))
    }

    private func review(_ request: ArchiveRequest, from origin: Phase = .choosing) async {
        reviewStart = origin
        let run = start(.checking)
        do {
            let engine = archiver(try environment.applyConfig())
            let task = Task.detached { try engine.review(request) }
            stopWork = { task.cancel() }
            let review = try await task.value
            guard run == generation else { return }
            phase = .confirming(review)
        } catch {
            guard run == generation else { return }
            fail(error, back: .choosing)
            if case ArchiveError.leftover(_, let id?) = error, isUnfinished(id, of: request) {
                unfinished = request
                unfinished?.resuming = id
            }
        }
    }

    /// Not when that copy ended, or is of another item with the same name.
    private func isUnfinished(_ id: String, of request: ArchiveRequest) -> Bool {
        guard let record = (try? environment.archives.load())?.first(where: { $0.id == id }) else { return true }
        return record.finishedAt == nil && record.source == request.source
    }

    /// Goes on with the copy that got in the way, after the same check and the same question.
    public func resumeUnfinished() async {
        guard case .choosing = phase, let unfinished else { return }
        await review(unfinished)
    }

    /// The same, right after it stopped.
    public func resumeStopped() async {
        guard case .stopped(let review, _, let leftover) = phase, canResume(review, leftover) else { return }
        var request = review.request
        request.resuming = copyID
        await self.review(request)
    }

    /// Not when everything ended but the last answer of the disk.
    func canResume(_ review: ArchiveReview, _ leftover: String) -> Bool {
        copyID != nil && leftover == review.workFolder
    }

    /// The copy that stopped is in the list, to go on some other day.
    var isStoppedInList: Bool { records.contains { $0.id == copyID } }

    /// Copies what is in the question on screen. The engine checks it all again.
    public func confirm() async {
        guard case .confirming(let review) = phase else { return }
        let engine: Archiver
        do {
            engine = archiver(try environment.applyConfig())
        } catch {
            return fail(error, back: .choosing)
        }
        _ = start(.copying(review))
        let id = review.request.resuming ?? UUID().uuidString
        copyID = id
        // Written before the first byte: whatever happens to the app, the list knows of it.
        var record = ArchiveRecord(id: id, review: review)
        var problem = remember(record)
        do {
            let copy = try await work { try engine.copy(review, id: id, progress: $0) }
            record.finish(copy)
            problem = remember(record)
            phase = .copied(copy)
            errorMessage = copy.historyProblem.map { "A cópia está pronta, mas o histórico não pôde ser gravado: " + DisplayText.printable($0) }
                ?? problem
        } catch ArchiveError.stopped(let leftover) {
            phase = .stopped(review, reason: nil, leftover: leftover)
            errorMessage = problem
        } catch ArchiveError.interrupted(let reason, let leftover) {
            phase = .stopped(review, reason: DisplayText.printable(reason), leftover: leftover)
            errorMessage = problem
        } catch {
            // Refused before writing anything, so there is nothing to remember.
            if review.request.resuming == nil { forget(id) }
            fail(error, back: .choosing)
        }
    }

    // MARK: - The original

    public func askRemoval() {
        guard case .copied(let copy) = phase, !copy.isIncomplete else { return }
        removalStart = phase
        _ = start(.confirmingRemoval(copy))
    }

    /// For an original that stayed on the Mac after an earlier copy.
    public func askRemoval(_ record: ArchiveRecord) async {
        guard case .list = phase else { return }
        disks = environment.archiveDisks()
        guard let mount = mount(of: record) else { return refuseMissing(record) }
        let shelf = ArchiveShelf(volume: environment.archiveVolume)
        reviewStart = .list
        let run = start(.checking)
        do {
            let copy = try await Task.detached { try shelf.copy(of: record, on: mount) }.value
            guard run == generation else { return }
            removalStart = .list
            _ = start(.confirmingRemoval(copy))
        } catch {
            guard run == generation else { return }
            fail(error, back: .list)
        }
    }

    /// The only path to `ArchiveRemover`: from the second question on screen.
    public func confirmRemoval() async {
        guard case .confirmingRemoval(let copy) = phase else { return }
        guard !isBlocked() else {
            phase = removalStart
            errorMessage = FileMoveModel.blockedMessage
            return
        }
        let remover: ArchiveRemover
        do {
            remover = ArchiveRemover(
                config: try environment.applyConfig(), history: environment.history, trash: environment.trash,
                home: environment.home, volume: environment.archiveVolume)
        } catch {
            return fail(error, back: removalStart)
        }
        _ = start(.removing(copy))
        do {
            let removal = try await work { try remover.moveOriginalToTrash(copy, progress: $0) }
            phase = .removed(copy, removal)
            var problem: String?
            if var record = (try? environment.archives.load())?.first(where: { $0.id == copy.id }) {
                record.removedAt = Date()
                record.checkedAt = record.removedAt
                record.problem = nil
                problem = remember(record)
            }
            if let doubt = removal.doubt {
                errorMessage = "O original saiu do lugar, mas " + DisplayText.printable(doubt) + "."
            } else if let detail = removal.historyProblem {
                errorMessage = "O original está na Lixeira, mas o histórico não pôde ser gravado: " + DisplayText.printable(detail)
            } else {
                errorMessage = problem
            }
            onMoved(copy.review.request.source)
        } catch is CancellationError {
            phase = removalStart
        } catch {
            fail(error, back: removalStart)
        }
    }

    // MARK: - What was archived before

    /// Reads the list and which disks are there.
    public func refreshList() {
        disks = environment.archiveDisks()
        do {
            records = try environment.archives.load()
        } catch {
            records = []
            if case .list = phase { errorMessage = message(for: error) }
        }
    }

    public func showList() {
        guard case .choosing = phase else { return }
        _ = start(.list)
        refreshList()
    }

    public func leaveList() {
        guard case .list = phase else { return }
        _ = start(.choosing)
    }

    public func isConnected(_ record: ArchiveRecord) -> Bool { mount(of: record) != nil }

    /// Reads all of it from the disk again. Nothing changes there.
    public func verify(_ record: ArchiveRecord) async {
        guard case .list = phase else { return }
        disks = environment.archiveDisks()
        guard let mount = mount(of: record) else { return refuseMissing(record) }
        let shelf = ArchiveShelf(volume: environment.archiveVolume)
        _ = start(.verifying(record))
        do {
            let verdict = try await work { try shelf.verify(record, on: mount, progress: $0) }
            phase = .list
            var record = record
            let name = DisplayText.printable(record.name)
            switch verdict {
            case .matches:
                record.checkedAt = Date()
                record.problem = nil
                notice = "“\(name)” está igual ao que foi copiado."
            case .differs(let reason):
                record.problem = "Não está como foi copiado. " + reason
            case .unreadable(let reason):
                record.problem = "Não foi possível ler tudo. " + reason
            case .notFound(let reason):
                errorMessage = "“\(name)”: " + DisplayText.printable(reason)
                return
            }
            errorMessage = record.problem.map { "“\(name)”: " + DisplayText.printable($0) }
            if let problem = remember(record) { errorMessage = problem }
        } catch {
            fail(error, back: .list)
        }
    }

    /// Goes on with a copy that did not end. When it did, and only the list did not know,
    /// checks it and writes that down.
    public func resume(_ record: ArchiveRecord) async {
        guard case .list = phase, record.finishedAt == nil else { return }
        disks = environment.archiveDisks()
        guard let mount = mount(of: record) else { return refuseMissing(record) }
        _ = start(.verifying(record))
        do {
            let engine = archiver(try environment.applyConfig())
            if let settled = try await work({ try engine.settle(record, on: mount, progress: $0) }) {
                phase = .list
                errorMessage = remember(settled)
                notice = "“\(DisplayText.printable(record.name))” já estava inteira no HD, e foi conferida agora."
                return
            }
        } catch {
            return fail(error, back: .list)
        }
        let request = ArchiveShelf(volume: environment.archiveVolume).request(toResume: record, on: mount)
        source = URL(fileURLWithPath: request.source)
        folder = URL(fileURLWithPath: request.folder)
        name = request.name
        await review(request, from: .list)
    }

    /// Only from the list: what is on the disk stays there.
    public func forget(_ record: ArchiveRecord) {
        guard case .list = phase else { return }
        clearError()
        forget(record.id)
    }

    private func forget(_ id: String) {
        do {
            try environment.archives.forget(id)
            records.removeAll { $0.id == id }
        } catch {
            errorMessage = message(for: error)
        }
    }

    /// What to tell when it could not be written down.
    private func remember(_ record: ArchiveRecord) -> String? {
        do {
            try environment.archives.save(record)
            records = try environment.archives.load()
            return nil
        } catch { return message(for: error) }
    }

    func mount(of record: ArchiveRecord) -> String? { 
        ArchiveShelf.mount(of: record, among: record.diskUUID.flatMap { disks[$0] } ?? [])
    }

    private func refuseMissing(_ record: ArchiveRecord) {
        clearError()
        let name = DisplayText.printable(record.diskName)
        errorMessage = record.diskUUID == nil
            ? "O HD “\(name)” não tem um identificador, então a Faxina não consegue reconhecê-lo depois. Abra a cópia pelo Finder."
            : "Ligue o HD “\(name)” e tente de novo."
    }

    // MARK: - Giving up

    /// Gives up what has not acted yet.
    public func cancel() {
        switch phase {
        case .checking, .confirming:
            stopWork?()
            _ = start(reviewStart)
        case .confirmingRemoval:
            _ = start(removalStart)
        case .choosing, .copying, .copied, .removing, .removed, .stopped, .list, .verifying:
            break
        }
    }

    /// The copy stops and what was written stays on the disk. The original always stays.
    public func stop() {
        guard stopWork != nil, isWorking || isVerifying else { return }
        isStopping = true
        stopWork?()
    }

    /// Back to the start, for another one. The disk stays chosen.
    public func startOver() {
        guard !isWorking, !isVerifying else { return }
        stopWork?()
        _ = start(.choosing)
        source = nil
        name = ""
    }

    /// From an unfinished copy, back to the same choice.
    public func tryAgain() {
        guard case .stopped = phase else { return }
        _ = start(.choosing)
    }

    /// The configuration changed: what was checked with the old one is worth nothing.
    /// A finished copy goes on being one, and moving the original checks again.
    public func reset() {
        switch phase {
        case .checking, .confirming, .confirmingRemoval: cancel()
        case .choosing, .list: clearError()
        case .copying, .copied, .removing, .removed, .stopped, .verifying: break
        }
    }

    // MARK: - Pieces

    private func archiver(_ config: Config) -> Archiver {
        Archiver(config: config, history: environment.history, home: environment.home, volume: environment.archiveVolume)
    }

    private func start(_ next: Phase) -> Int {
        generation += 1
        phase = next
        progress = nil
        isStopping = false
        stopWork = nil
        clearError()
        return generation
    }

    private func fail(_ error: any Error, back: Phase) {
        phase = back
        guard !(error is CancellationError) else { return }
        errorMessage = message(for: error)
        if case ArchiveError.protected = error { needsSettings = true }
    }

    /// Runs `body` away from the screen, with the Mac kept awake, showing how far it is.
    private func work<T: Sendable>(
        _ body: @escaping @Sendable (@escaping @Sendable (ArchiveProgress) -> Void) throws -> T
    ) async throws -> T {
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled], reason: "Copiando para o HD")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        // Thousands of small files a second would leave the screen no time to answer.
        let latest = Latest()
        let task = Task.detached { try body { latest.set($0) } }
        stopWork = { task.cancel() }
        let watcher = Task { [weak self] in
            while !Task.isCancelled {
                if let now = latest.value { self?.progress = now }
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
        defer {
            watcher.cancel()
            stopWork = nil
            isStopping = false
        }
        return try await task.value
    }

    private final class Latest: @unchecked Sendable {
        private let lock = NSLock()
        private var progress: ArchiveProgress?
        var value: ArchiveProgress? { lock.withLock { progress } }
        func set(_ new: ArchiveProgress) { lock.withLock { progress = new } }
    }
}
