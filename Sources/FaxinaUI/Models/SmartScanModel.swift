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
        /// Cleaned after the scan. What is left was not measured. Not `whole` when some
        /// of what was confirmed stayed.
        case cleaned(whole: Bool)
        /// Things were removed after it was measured, and may have gone there.
        case outdated
        /// No folder to look in was chosen.
        case noFolder
        case failed(String)
        /// The screen has the copies of a single file, with something chosen.
        case inUse
        /// The scheduled scan does not look at it.
        case leftOut
        case notChecked
    }

    private(set) var phase: Phase = .idle
    public var errorMessage: String?

    /// Something is being removed: what is measured meanwhile would be wrong.
    var isBlocked: () -> Bool = { false }
    var onStart: () -> Void = {}
    /// `isWhole`: every step looked, now, at all it had to.
    var onFinish: (_ isScheduled: Bool, _ isWhole: Bool) -> Void = { _, _ in }
    /// Nobody asked for the last one: it was the time for it.
    private(set) var isScheduled = false

    /// What `total` leaves out.
    enum Coverage: Equatable {
        case complete
        /// What was left by a cleanup.
        case afterCleaning
        /// What a search that did not end may find.
        case searching
        /// Something that was not looked at, or could not be read.
        case partial
    }

    private var startedAt = Date.distantPast
    private var failures: [Step: String] = [:]
    private var withoutFolder: Set<Step> = []
    private var looked: Set<Step> = []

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

    /// To compare files is to read them whole: too much for nobody asking.
    var steps: [Step] { isScheduled ? Step.allCases.filter { $0 != .duplicates } : Step.allCases }

    public func scan() async { await scan(isScheduled: false) }

    func scan(isScheduled: Bool) async {
        guard !isScanning else { return }
        guard !isBlocked() else {
            errorMessage = FileMoveModel.blockedMessage
            return
        }
        reset()
        self.isScheduled = isScheduled
        onStart()
        let run = generation
        startedAt = Date()
        for step in steps {
            phase = .scanning(step)
            guard !isBusy(step), !isScheduled || !isKept(step) else { continue }
            let failure = await look(step)
            guard run == generation else { return }
            failures[step] = failure
            // Not when it was cancelled on its own screen, or changed there meanwhile.
            if failure == nil, case .found = status(of: step) { looked.insert(step) }
        }
        phase = .results(Date())
        onFinish(isScheduled, looked.union(withoutFolder).isSuperset(of: Step.allCases))
    }

    /// What went wrong, if anything.
    private func look(_ step: Step) async -> String? {
        // A broken configuration is explained by the search itself.
        let config = try? environment.scanConfig()
        switch step {
        case .projects:
            if config?.roots.isEmpty == true {
                withoutFolder.insert(step)
                return nil
            }
            // Without a plan, `faxina apply` takes the last one: not one nobody asked for.
            await cleanup.scan(keepsPlan: !isScheduled)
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
            await trash.scan(withDisks: !isScheduled)
            return trash.phase == .idle ? trash.errorMessage : nil
        }
    }

    /// Nobody asked for this scan, so it does not take away what someone may be reading, or
    /// the report of a removal that left something behind.
    private func isKept(_ step: Step) -> Bool {
        switch status(of: step) {
        case .cleaned(whole: false): return true
        case .cleaned, .found, .outdated, .inUse: if environment.isInUse() { return true }
        case .searching, .noFolder, .leftOut, .failed, .notChecked: break
        }
        let model: FileMoveModel? = step == .largeFiles ? files : step == .duplicates ? duplicates : nil
        guard case .done(let review, let results, let stopped) = model?.phase else { return false }
        return stopped || !review.refused.isEmpty || results.contains { if case .trashed = $0.outcome { false } else { true } }
    }

    /// Someone is using that screen, which stays with what it already found: its own search
    /// is running, something was chosen there, or it is asking or removing.
    private func isBusy(_ step: Step) -> Bool {
        switch step {
        case .projects:
            switch cleanup.phase {
            case .scanning, .checking, .confirming, .cleaning: true
            case .results: cleanup.isEdited
            case .idle, .done: false
            }
        case .junk:
            switch junk.phase {
            case .scanning, .checking, .confirming, .cleaning: true
            case .results: junk.isEdited
            case .idle, .done: false
            }
        case .largeFiles: Self.isBusy(files)
        case .duplicates: Self.isBusy(duplicates)
        case .trash: trash.phase == .scanning
        }
    }

    private static func isBusy(_ model: FileMoveModel) -> Bool {
        switch model.phase {
        case .scanning, .checking, .confirming, .moving: true
        case .results: model.hasChoice
        case .idle, .done: false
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
        looked = []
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
            if case .done(_, let review, let results, let stopped) = cleanup.phase {
                return .cleaned(whole: CleanupModel.isClean(review, results, stoppedEarly: stopped))
            }
            guard let plan = cleanup.plan else { return missing(step) }
            return .found(
                size: plan.candidates.reduce(0) { $0 + $1.realSize }, count: plan.candidates.count,
                incomplete: plan.skipped.contains { $0.unread == true })
        case .junk:
            if case .scanning = junk.phase { return .searching }
            if case .done(let review, let results, let stopped) = junk.phase {
                return .cleaned(whole: JunkModel.isClean(review, results, stoppedEarly: stopped))
            }
            guard let found = junk.found else { return missing(step) }
            return .found(
                size: found.size,
                count: found.caches.items.count + found.logs.reduce(0) { $0 + $1.files.count } + found.installers.count,
                incomplete: found.cacheError != nil || found.skipped.contains { $0.unread == true })
        case .largeFiles:
            if case .scanning = files.phase { return .searching }
            guard let result = files.result else { return missing(step) }
            return .found(
                size: FoundFile.space(of: result.files), count: result.files.count,
                incomplete: !result.unreadable.isEmpty || !result.refusedRoots.isEmpty)
        case .duplicates:
            if case .scanning = duplicates.phase { return .searching }
            // The copies of one file say nothing about the others.
            if duplicates.checkedFile != nil, Self.isBusy(duplicates) { return .inUse }
            guard let result = duplicates.result, duplicates.checkedFile == nil else { return missing(step) }
            return .found(
                size: result.groups.reduce(0) { $0 + duplicates.freed($1) }, count: result.groups.count,
                incomplete: !result.unreadable.isEmpty || !result.refusedRoots.isEmpty || result.skipped > 0)
        case .trash:
            if trash.phase == .scanning { return .searching }
            guard case .results(let found, _) = trash.phase else { return missing(step) }
            if trash.isOutdated { return .outdated }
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
        if case .results = phase, !steps.contains(step) { return .leftOut }
        return failures[step].map(Status.failed) ?? .notChecked
    }

    /// What it shows was found before this smart scan, on its own screen, and left alone.
    func isFromBefore(_ step: Step) -> Bool {
        guard case .found = status(of: step) else { return false }
        let date: Date? =
            switch step {
            case .projects: cleanup.plan?.createdAt
            case .junk: junk.foundAt
            case .largeFiles: files.foundAt
            case .duplicates: duplicates.foundAt
            case .trash: nil
            }
        return date.map { $0 < startedAt } ?? false
    }

    /// Projects and junk, the ones that can be made again or that nobody opens. Personal
    /// files are for the person to judge, so they are not promised here.
    var total: Int64 {
        var total: Int64 = 0
        var folders: [String: Int64] = [:]
        if case .found(let size, _, _) = status(of: .projects), let plan = cleanup.plan {
            total = size
            folders = Dictionary(plan.candidates.map { ($0.path, $0.realSize) }, uniquingKeysWith: max)
        }
        if case .found = status(of: .junk), let found = junk.found {
            total += Self.size(of: found, outside: folders)
        }
        return total
    }

    /// Some of `total` was found before this smart scan.
    var hasOldTotal: Bool { isFromBefore(.projects) || isFromBefore(.junk) }

    var coverage: Coverage {
        let parts = [Step.projects, .junk].map { step -> Coverage in
            switch status(of: step) {
            case .found(_, _, false): .complete
            case .cleaned: .afterCleaning
            case .searching: .searching
            case .found, .outdated, .noFolder, .failed, .inUse, .leftOut, .notChecked: .partial
            }
        }
        return [.searching, .partial, .afterCleaning].first(where: parts.contains) ?? .complete
    }

    /// Without what already counted in `folders`, given with their sizes.
    static func size(of junk: JunkScanResult, outside folders: [String: Int64]) -> Int64 {
        guard !folders.isEmpty else { return junk.size }
        // What each folder above them has inside that already counted.
        var inside: [String: Int64] = [:]
        for (folder, size) in folders {
            for parent in ancestors(of: folder) { inside[parent, default: 0] += size }
        }
        func counted(_ path: String) -> Bool {
            folders[path] != nil || ancestors(of: path).contains { folders[$0] != nil }
        }
        var rest = junk
        rest.caches.items = junk.caches.items.filter { !counted($0.path) }.map { item in
            var item = item
            item.size = max(item.size - (inside[item.path] ?? 0), 0)
            return item
        }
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
