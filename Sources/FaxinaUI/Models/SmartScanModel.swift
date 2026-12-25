import FaxinaCore
import Foundation
import Observation

/// Every search of the app, one after the other, summed up on one screen.
///
/// It only asks the models of the other screens to look, and reads what they have now:
/// it has no result of its own to get old, and no way to remove or to choose anything.
@MainActor @Observable
public final class SmartScanModel {
    enum Step: CaseIterable {
        case projects, junk, largeFiles, duplicates, trash
    }

    enum Phase: Equatable {
        case idle
        case scanning(Step)
        /// When it finished.
        case results(Date)
    }

    enum Status: Equatable {
        /// `incomplete`: something could not be read, so there may be more.
        case found(size: Int64, count: Int, incomplete: Bool)
        case searching
        /// Cleaned after the scan. What is left was not measured.
        case cleaned
        /// No folder to look in was chosen.
        case noFolder
        case failed(String)
        case notChecked
    }

    private(set) var phase: Phase = .idle
    public var errorMessage: String?

    /// Something is being removed: what is measured meanwhile would be wrong.
    var isBlocked: () -> Bool = { false }

    private var failures: [Step: String] = [:]
    private var withoutFolder: Set<Step> = []
    /// The folders of projects, as the configuration has them.
    private var roots: Set<String> = []

    private let environment: AppEnvironment
    private let cleanup: CleanupModel
    private let junk: JunkModel
    private let files: LargeFilesModel
    private let duplicates: DuplicatesModel
    private let trash: TrashModel
    /// Changes whenever what is running stops mattering.
    private var generation = 0

    init(
        environment: AppEnvironment, cleanup: CleanupModel, junk: JunkModel, files: LargeFilesModel,
        duplicates: DuplicatesModel, trash: TrashModel
    ) {
        self.environment = environment
        self.cleanup = cleanup
        self.junk = junk
        self.files = files
        self.duplicates = duplicates
        self.trash = trash
    }

    var isScanning: Bool {
        if case .scanning = phase { true } else { false }
    }

    // MARK: - Look

    public func scan() async {
        guard !isScanning else { return }
        guard !isBlocked() else {
            errorMessage = FileMoveModel.blockedMessage
            return
        }
        reset()
        let run = generation
        for step in Step.allCases {
            phase = .scanning(step)
            let failure = await look(step)
            guard run == generation else { return }
            failures[step] = failure
        }
        phase = .results(Date())
    }

    /// What went wrong, if anything. A screen that is asking something, or removing, is
    /// left alone, with what it already found.
    private func look(_ step: Step) async -> String? {
        guard !isBusy(step) else { return nil }
        // A broken configuration is explained by the search itself.
        let config = try? environment.scanConfig()
        switch step {
        case .projects:
            roots = Set(config?.roots ?? [])
            if config?.roots.isEmpty == true {
                withoutFolder.insert(step)
                return nil
            }
            await cleanup.scan()
            return cleanup.phase == .idle ? cleanup.errorMessage : nil
        case .junk:
            await junk.scan()
            return junk.phase == .idle ? junk.errorMessage : nil
        case .largeFiles, .duplicates:
            if config != nil, (config?.fileRoots ?? []).isEmpty {
                withoutFolder.insert(step)
                return nil
            }
            if step == .largeFiles { await files.scan() } else { await duplicates.scan() }
            let model: FileMoveModel = step == .largeFiles ? files : duplicates
            return model.phase == .idle ? model.errorMessage : nil
        case .trash:
            await trash.scan()
            return trash.phase == .idle ? trash.errorMessage : nil
        }
    }

    private func isBusy(_ step: Step) -> Bool {
        switch step {
        case .projects:
            switch cleanup.phase {
            case .checking, .confirming, .cleaning: true
            case .idle, .scanning, .results, .done: false
            }
        case .junk:
            switch junk.phase {
            case .checking, .confirming, .cleaning: true
            case .idle, .scanning, .results, .done: false
            }
        case .largeFiles: Self.isBusy(files)
        case .duplicates: Self.isBusy(duplicates)
        case .trash: false
        }
    }

    private static func isBusy(_ model: FileMoveModel) -> Bool {
        switch model.phase {
        case .checking, .confirming, .moving: true
        case .idle, .scanning, .results, .done: false
        }
    }

    /// Stops the search that is running. What the others found stays on their screens.
    public func cancel() {
        guard case .scanning(let step) = phase else { return }
        reset()
        guard status(of: step) == .searching else { return }
        switch step {
        case .projects: cleanup.cancel()
        case .junk: junk.cancel()
        case .largeFiles: files.cancel()
        case .duplicates: duplicates.cancel()
        case .trash: trash.reset()
        }
    }

    /// Forgets the summary, after the configuration changed.
    public func reset() {
        generation += 1
        phase = .idle
        errorMessage = nil
        failures = [:]
        withoutFolder = []
    }

    /// The last thing the search that is running said it was doing.
    var progress: String {
        guard case .scanning(let step) = phase else { return "" }
        return switch step {
        case .projects: cleanup.progress
        case .junk: junk.progress
        case .largeFiles: files.progress
        case .duplicates: duplicates.progress
        case .trash: ""
        }
    }

    // MARK: - Summary

    func status(of step: Step) -> Status {
        switch step {
        case .projects:
            if case .scanning = cleanup.phase { return .searching }
            if case .done = cleanup.phase { return .cleaned }
            guard let plan = cleanup.plan else { return missing(step) }
            let unread = plan.skipped.contains { roots.contains($0.path) || plan.roots.contains($0.path) }
            return .found(
                size: plan.candidates.reduce(0) { $0 + $1.realSize }, count: plan.candidates.count,
                incomplete: unread || plan.roots.isEmpty)
        case .junk:
            if case .scanning = junk.phase { return .searching }
            if case .done = junk.phase { return .cleaned }
            guard let found = junk.found else { return missing(step) }
            return .found(
                size: found.size,
                count: found.caches.items.count + found.logs.reduce(0) { $0 + $1.files.count } + found.installers.count,
                incomplete: found.cacheError != nil)
        case .largeFiles:
            if case .scanning = files.phase { return .searching }
            guard let result = files.result else { return missing(step) }
            return .found(
                size: FoundFile.space(of: result.files), count: result.files.count,
                incomplete: !result.unreadable.isEmpty || !result.refusedRoots.isEmpty)
        case .duplicates:
            if case .scanning = duplicates.phase { return .searching }
            // The copies of one file say nothing about the others.
            guard let result = duplicates.result, duplicates.checkedFile == nil else { return missing(step) }
            return .found(
                size: result.groups.reduce(0) { $0 + duplicates.freed($1) }, count: result.groups.count,
                incomplete: !result.unreadable.isEmpty || !result.refusedRoots.isEmpty || result.skipped > 0)
        case .trash:
            if trash.phase == .scanning { return .searching }
            guard case .results(let found, _) = trash.phase else { return missing(step) }
            var count = 0
            var complete = true
            for one in found {
                if case .read(_, let items, let incomplete) = one.content {
                    count += items
                    if incomplete { complete = false }
                } else {
                    complete = false
                }
            }
            return .found(size: found.reduce(0) { $0 + $1.size }, count: count, incomplete: !complete)
        }
    }

    private func missing(_ step: Step) -> Status {
        if withoutFolder.contains(step) { return .noFolder }
        return failures[step].map(Status.failed) ?? .notChecked
    }

    /// Projects and junk, the ones that can be made again or that nobody opens. Personal
    /// files are for the person to judge, so they are not promised here.
    var total: Int64 {
        var total: Int64 = 0
        var folders: [String] = []
        if case .found(let size, _, _) = status(of: .projects), let plan = cleanup.plan {
            total = size
            folders = plan.candidates.map(\.path)
        }
        if case .found = status(of: .junk), let found = junk.found {
            total += Self.size(of: found, outside: folders)
        }
        return total
    }

    /// Both parts of `total` were looked at, with nothing left unread.
    var isTotalComplete: Bool {
        [Step.projects, .junk].allSatisfy {
            if case .found(_, _, false) = status(of: $0) { true } else { false }
        }
    }

    /// Without what is in one of `folders`, or around it: that already counted.
    static func size(of junk: JunkScanResult, outside folders: [String]) -> Int64 {
        guard !folders.isEmpty else { return junk.size }
        let known = Set(folders)
        var around = Set<String>()
        for folder in folders { around.formUnion(ancestors(of: folder)) }
        func counted(_ path: String) -> Bool {
            known.contains(path) || around.contains(path) || ancestors(of: path).contains(where: known.contains)
        }
        var rest = junk
        rest.caches.items.removeAll { counted($0.path) }
        for index in rest.logs.indices { rest.logs[index].files.removeAll { counted($0.path) } }
        rest.installers.removeAll { counted($0.file.path) }
        return rest.size
    }

    private static func ancestors(of path: String) -> [String] {
        var result: [String] = []
        var current = (path as NSString).deletingLastPathComponent
        while current.count > 1 {
            result.append(current)
            current = (current as NSString).deletingLastPathComponent
        }
        return result
    }

    /// What the searches left out, and why. Each folder once per reason.
    var skipped: [Skipped] {
        var seen = Set<String>()
        var all = (cleanup.plan?.skipped ?? []) + (junk.found?.skipped ?? [])
        let personal = [
            files.result.map { ($0.refusedRoots, $0.unreadable) },
            duplicates.result.map { ($0.refusedRoots, $0.unreadable) },
        ]
        for case let (refused, unreadable)? in personal {
            all += refused.map { Skipped(path: $0.path, reason: $0.reason) }
            all += unreadable.map { Skipped(path: $0, reason: "O macOS não deixou ler.") }
        }
        return all.filter { seen.insert($0.path + "\n" + $0.reason).inserted }
    }
}
