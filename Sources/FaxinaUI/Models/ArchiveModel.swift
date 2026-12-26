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

    /// Something is being removed on another screen: only one acts at a time.
    var isBlocked: () -> Bool = { false }
    /// The original left its place.
    var onMoved: (_ path: String) -> Void = { _ in }

    private let environment: AppEnvironment
    private var stopWork: (() -> Void)?
    /// Changes whenever what is running stops mattering.
    private var generation = 0

    public init(environment: AppEnvironment = .live) {
        self.environment = environment
    }

    public var isCopying: Bool { if case .copying = phase { true } else { false } }
    /// While true, the original may be on its way to the Trash.
    public var isRemoving: Bool { if case .removing = phase { true } else { false } }
    private var isWorking: Bool { isCopying || isRemoving }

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
    }

    // MARK: - Check and copy

    public func review() async {
        guard case .choosing = phase, let source, let folder, canReview else { return }
        let request = ArchiveRequest(source: source.path, folder: folder.path, name: name)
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
        }
    }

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
        do {
            let copy = try await work { try engine.copy(review, progress: $0) }
            phase = .copied(copy)
            errorMessage = copy.historyProblem.map { "A cópia está pronta, mas o histórico não pôde ser gravado: " + DisplayText.printable($0) }
        } catch ArchiveError.stopped(let leftover) {
            phase = .stopped(review, reason: nil, leftover: leftover)
        } catch ArchiveError.interrupted(let reason, let leftover) {
            phase = .stopped(review, reason: DisplayText.printable(reason), leftover: leftover)
        } catch {
            fail(error, back: .choosing)
        }
    }

    // MARK: - The original

    public func askRemoval() {
        guard case .copied(let copy) = phase, !copy.isIncomplete else { return }
        _ = start(.confirmingRemoval(copy))
    }

    /// The only path to `ArchiveRemover`: from the second question on screen.
    public func confirmRemoval() async {
        guard case .confirmingRemoval(let copy) = phase else { return }
        guard !isBlocked() else {
            phase = .copied(copy)
            errorMessage = FileMoveModel.blockedMessage
            return
        }
        let remover: ArchiveRemover
        do {
            remover = ArchiveRemover(
                config: try environment.applyConfig(), history: environment.history, trash: environment.trash,
                home: environment.home, volume: environment.archiveVolume)
        } catch {
            return fail(error, back: .copied(copy))
        }
        _ = start(.removing(copy))
        do {
            let removal = try await work { try remover.moveOriginalToTrash(copy, progress: $0) }
            phase = .removed(copy, removal)
            if let doubt = removal.doubt {
                errorMessage = "O original saiu do lugar, mas " + DisplayText.printable(doubt) + "."
            } else if let problem = removal.historyProblem {
                errorMessage = "O original está na Lixeira, mas o histórico não pôde ser gravado: " + DisplayText.printable(problem)
            }
            onMoved(copy.review.request.source)
        } catch is CancellationError {
            phase = .copied(copy)
        } catch {
            fail(error, back: .copied(copy))
        }
    }

    // MARK: - Giving up

    /// Gives up what has not acted yet.
    public func cancel() {
        switch phase {
        case .checking, .confirming:
            stopWork?()
            _ = start(.choosing)
        case .confirmingRemoval(let copy):
            _ = start(.copied(copy))
        case .choosing, .copying, .copied, .removing, .removed, .stopped:
            break
        }
    }

    /// The copy stops and what was written stays on the disk. The original always stays.
    public func stop() {
        guard isWorking else { return }
        isStopping = true
        stopWork?()
    }

    /// Back to the start, for another one. The disk stays chosen.
    public func startOver() {
        guard !isWorking else { return }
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
        case .choosing: clearError()
        case .copying, .copied, .removing, .removed, .stopped: break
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
