@testable import FaxinaCore
import Foundation
import Testing

@testable import FaxinaUI

/// Runs something on the main actor right after the configuration was read some times.
private final class Reads: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var target = 0
    private var action: (@MainActor @Sendable () -> Void)?

    @MainActor func at(_ target: Int, _ action: @escaping @MainActor @Sendable () -> Void) {
        lock.withLock { (self.target, self.action) = (target, action) }
    }
    func note() {
        let now = lock.withLock {
            count += 1
            return count == target ? action : nil
        }
        if let now { Task { @MainActor in now() } }
    }
}

@MainActor private struct Screens {
    let cleanup: CleanupModel
    let junk: JunkModel
    let files: LargeFilesModel
    let duplicates: DuplicatesModel
    let trash: TrashModel
    let smart: SmartScanModel

    init(_ environment: AppEnvironment) {
        cleanup = CleanupModel(environment: environment)
        junk = JunkModel(environment: environment)
        files = LargeFilesModel(environment: environment, scannedSize: 1_000_000)
        duplicates = DuplicatesModel(environment: environment, scannedSize: 1_000)
        trash = TrashModel(environment: environment)
        smart = SmartScanModel(
            environment: environment, cleanup: cleanup, junk: junk, files: files, duplicates: duplicates, trash: trash)
    }
}

extension Sandbox {
    /// A bit of everything the smart scan looks for.
    fileprivate func fill() throws {
        let big = String(repeating: "x", count: 1_500_000)
        try project("app")
        try file("home/Library/Caches/Firefox/Profiles/a/cache2/data", big)
        try file("home/Docs/one.bin", big)
        try file("home/Docs/two.bin", big)
        try file("home/.Trash/old.bin", big)
    }
}

@MainActor @Suite struct SmartScanModelTests {
    @Test func addsUpOnlyProjectsAndJunk() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        let screens = Screens(box.environment)

        await screens.smart.scan()

        guard case .results = screens.smart.phase else {
            Issue.record("did not finish")
            return
        }
        let plan = try #require(screens.cleanup.plan)
        let junk = try #require(screens.junk.found)
        let projects = plan.candidates.reduce(0) { $0 + $1.realSize }
        #expect(projects > 0 && junk.size > 1_000_000)
        #expect(screens.smart.total == projects + junk.size)
        #expect(screens.smart.coverage == .complete)
        #expect(screens.smart.status(of: .projects) == .found(size: projects, count: 1, incomplete: false))
        for step in [SmartScanModel.Step.largeFiles, .duplicates, .trash] {
            guard case .found(let size, let count, false) = screens.smart.status(of: step) else {
                Issue.record("\(step): \(screens.smart.status(of: step))")
                continue
            }
            #expect(size > 1_000_000 && count > 0)
        }
        // It only looked, and no personal file came chosen.
        #expect(screens.files.selection.isEmpty && screens.duplicates.selection.isEmpty)
        #expect(box.exists("work/app/node_modules") && box.exists("home/Library/Caches/Firefox/Profiles/a/cache2/data"))
        #expect(box.exists("home/Docs/one.bin") && box.exists("home/Docs/two.bin") && box.exists("home/.Trash/old.bin"))
        #expect(!box.exists("history.jsonl"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: box.url("trash").path).isEmpty)
    }

    @Test func theButtonOnlyAsks() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        let state = AppState(environment: box.environment)
        await state.smart.scan()
        #expect(state.junk.selectedCount == 1)

        await state.reviewJunk()

        #expect(state.section == .junk)
        guard case .confirming(let review) = state.junk.phase else {
            Issue.record("no question was asked")
            return
        }
        #expect(review.count == 1)
        #expect(box.exists("home/Library/Caches/Firefox/Profiles/a/cache2/data") && !box.exists("history.jsonl"))
    }

    @Test func whatWasCleanedLeavesTheTotal() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        let state = AppState(environment: box.environment)
        await state.smart.scan()
        let before = state.smart.total
        let junk = try #require(state.junk.found).size

        await state.reviewJunk()
        await state.junk.confirm()

        #expect(!box.exists("home/Library/Caches/Firefox/Profiles/a/cache2/data"))
        #expect(state.smart.status(of: .junk) == .cleaned(whole: true))
        #expect(state.smart.total == before - junk && state.smart.coverage == .afterCleaning)
    }

    @Test func cancellingStopsTheSearchThatIsRunning() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        for (index, step) in SmartScanModel.Step.allCases.enumerated() {
            let reads = Reads()
            var environment = box.environment
            let config = environment.scanConfig
            environment.scanConfig = {
                reads.note()
                return try config()
            }
            let screens = Screens(environment)
            var cancelled = false
            // Each search reads the configuration after the smart scan did. What is queued
            // then runs as soon as the search is under way, however quick it is.
            reads.at(2 * index + 2) {
                #expect(screens.smart.phase == .scanning(step))
                #expect(screens.smart.status(of: step) == .searching)
                screens.smart.cancel()
                #expect(screens.smart.phase == .idle)
                #expect(screens.smart.status(of: step) == .notChecked)
                cancelled = true
            }

            await screens.smart.scan()

            #expect(cancelled, "\(step)")
            #expect(screens.smart.phase == .idle)
            #expect(screens.smart.status(of: step) == .notChecked)
            #expect(screens.cleanup.errorMessage == nil && screens.junk.errorMessage == nil)
            #expect(screens.files.errorMessage == nil && screens.duplicates.errorMessage == nil)
        }
    }

    @Test func startsAgainRightAfterCancelling() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        let reads = Reads()
        var environment = box.environment
        let config = environment.scanConfig
        environment.scanConfig = {
            reads.note()
            return try config()
        }
        let screens = Screens(environment)
        var second: Task<Void, Never>?
        reads.at(2) {
            #expect(screens.cleanup.phase == .scanning)
            screens.smart.cancel()
            second = Task { await screens.smart.scan() }
        }

        await screens.smart.scan()
        await second?.value

        #expect(screens.smart.coverage == .complete)
        guard case .results = screens.smart.phase else {
            Issue.record("the cancelled search got in the way")
            return
        }
    }

    @Test func oneFailureDoesNotStopTheOthers() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.project("app")
        try box.file("home/Docs/one.bin", String(repeating: "x", count: 1_500_000))
        // A link in place of the caches is refused.
        try FileManager.default.createDirectory(at: box.url("home/Library"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: box.url("home/Library/Caches"), withDestinationURL: box.url("work"))
        let screens = Screens(box.environment)

        await screens.smart.scan()

        guard case .failed(let reason) = screens.smart.status(of: .junk) else {
            Issue.record("\(screens.smart.status(of: .junk))")
            return
        }
        #expect(!reason.isEmpty)
        #expect(screens.smart.total > 0 && screens.smart.coverage == .partial)
        guard case .found(_, 1, false) = screens.smart.status(of: .largeFiles) else {
            Issue.record("\(screens.smart.status(of: .largeFiles))")
            return
        }
    }

    @Test func saysWhenNoFolderWasChosen() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        var environment = box.environment
        environment.scanConfig = { Config(roots: [], protectedPaths: [], idleDays: 0, rules: []) }
        let screens = Screens(environment)

        await screens.smart.scan()

        for step in [SmartScanModel.Step.projects, .largeFiles, .duplicates] {
            #expect(screens.smart.status(of: step) == .noFolder)
        }
        guard case .found = screens.smart.status(of: .junk) else {
            Issue.record("the junk needs no folder")
            return
        }
        #expect(screens.smart.coverage == .partial)
    }

    @Test func aBrokenConfigurationIsExplained() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        struct Broken: LocalizedError { var errorDescription: String? { "quebrada" } }
        var environment = box.environment
        environment.scanConfig = { throw Broken() }
        let screens = Screens(environment)

        await screens.smart.scan()

        for step in SmartScanModel.Step.allCases { #expect(screens.smart.status(of: step) == .failed("quebrada")) }
        #expect(SmartText.headline(total: 0, screens.smart.coverage) == "Não deu para medir tudo")
    }

    @Test func aRootThatIsGoneIsNotAnEmptyResult() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        var environment = box.environment
        let rules = try environment.scanConfig().rules
        let roots = [box.url("work").path, box.url("gone").path]
        environment.scanConfig = { Config(roots: roots, protectedPaths: [], idleDays: 0, rules: rules) }
        let screens = Screens(environment)

        await screens.smart.scan()

        guard case .found(_, 1, true) = screens.smart.status(of: .projects) else {
            Issue.record("\(screens.smart.status(of: .projects))")
            return
        }
        #expect(screens.smart.skipped.contains { $0.path == box.url("gone").path })
    }

    @Test func aQuestionOnAnotherScreenIsLeftAlone() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        let screens = Screens(box.environment)
        await screens.junk.scan()
        await screens.junk.review()
        let question = screens.junk.phase

        await screens.smart.scan()

        #expect(screens.junk.phase == question)
        guard case .confirming = question, case .found = screens.smart.status(of: .junk) else {
            Issue.record("the question was lost")
            return
        }
    }

    @Test func waitsWhileSomethingIsRemoved() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let screens = Screens(box.environment)
        screens.smart.isBlocked = { true }

        await screens.smart.scan()

        #expect(screens.smart.phase == .idle && screens.cleanup.phase == .idle)
        #expect(screens.smart.errorMessage == FileMoveModel.blockedMessage)
    }

    @Test func newSettingsForgetTheSummary() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        let state = AppState(environment: box.environment)
        await state.smart.scan()

        state.settings.onChange?()

        #expect(state.smart.phase == .idle && state.smart.total == 0)
        for step in SmartScanModel.Step.allCases { #expect(state.smart.status(of: step) == .notChecked) }
    }

    @Test func theCopiesOfOneFileAreNotEveryDuplicate() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        let screens = Screens(box.environment)
        await screens.duplicates.scan(for: box.url("home/Docs/one.bin"))
        #expect(screens.duplicates.result?.groups.count == 1)
        #expect(screens.smart.status(of: .duplicates) == .notChecked)
    }

    @Test func nothingCountsTwice() {
        func file(_ path: String, _ inode: UInt64) -> FoundFile {
            FoundFile(
                path: path, size: 10, length: 10, modified: .now, lastUsed: nil, kind: .installer, device: 1,
                inode: inode, sharesSpace: false)
        }
        let junk = JunkScanResult(
            caches: CacheScanResult(items: [], skipped: [], unknown: 0),
            logs: [LogGroup(path: "/h/Library/Logs/A", name: "A", files: [file("/h/Library/Logs/A/a.log", 1)])],
            installers: [
                Installer(file: file("/h/Downloads/app/node_modules/x/x.pkg", 2), installedApp: nil),
                Installer(file: file("/h/Downloads/app/node_modules-2/x.pkg", 3), installedApp: nil),
            ])
        #expect(SmartScanModel.size(of: junk, outside: [:]) == 30)
        #expect(SmartScanModel.size(of: junk, outside: ["/h/Downloads/app/node_modules": 10]) == 20)
    }

    @Test func aCacheAroundAProjectOnlyLosesWhatAlreadyCounted() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        let screens = Screens(box.environment)
        await screens.junk.scan()
        let junk = try #require(screens.junk.found)
        let cache = try #require(junk.caches.items.first)
        let inside = cache.path + "/app/node_modules"
        #expect(SmartScanModel.size(of: junk, outside: [inside: 1000]) == junk.size - 1000)
        #expect(SmartScanModel.size(of: junk, outside: [cache.path + "-2/node_modules": 1000]) == junk.size)
    }

    @Test func saysNothingOnlyWhenEverythingWasRead() {
        #expect(SmartText.value(.found(size: 0, count: 0, incomplete: false)) == "Nada")
        #expect(SmartText.value(.found(size: 0, count: 0, incomplete: true)) == "Não deu para ver tudo")
        #expect(SmartText.headline(total: 0, .complete).hasPrefix("Nada para limpar"))
        #expect(!SmartText.detail(.trash, .found(size: 0, count: 0, incomplete: true)).contains("Vazias"))
        #expect(SmartText.gap(total: 1, .complete).isEmpty && !SmartText.gap(total: 1, .partial).isEmpty)
        let now = Date()
        #expect(SmartText.when(now, now: now).hasPrefix("Verificado hoje às "))
        #expect(SmartText.when(now.addingTimeInterval(-3 * 86_400), now: now).hasPrefix("Verificado em "))
    }

    @Test func nothingIsClaimedAboutFoldersThatWereNotRead() async throws {
        let box = try Sandbox()
        let closed = ["work/secret", "home/Downloads", "home/Library/Logs", "home/Docs/closed"]
        defer {
            for folder in closed { chmod(box.url(folder).path, 0o755) }
            box.remove()
        }
        for folder in closed { try box.file(folder + "/a") }
        for folder in closed { try #require(chmod(box.url(folder).path, 0) == 0) }
        let screens = Screens(box.environment)

        await screens.smart.scan()

        for step in [SmartScanModel.Step.projects, .junk, .largeFiles, .duplicates] {
            let status = screens.smart.status(of: step)
            #expect(status == .found(size: 0, count: 0, incomplete: true), "\(step)")
            #expect(SmartText.value(status) == "Não deu para ver tudo")
        }
        #expect(SmartText.headline(total: screens.smart.total, screens.smart.coverage) == "Não deu para medir tudo")
    }

    @Test func aFolderOfFilesThatIsGoneIsNotAnEmptyResult() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let screens = Screens(box.environment)
        await screens.smart.scan()
        #expect(screens.smart.status(of: .largeFiles) == .found(size: 0, count: 0, incomplete: true))
        #expect(screens.smart.skipped.contains { $0.path == box.url("home/Docs").path })
    }

    @Test func aMissingRootIsSaidEvenWithAQuestionOpen() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.project("app")
        var environment = box.environment
        var config = try environment.scanConfig()
        config.roots.append(box.url("gone").path)
        environment.scanConfig = { [config] in config }
        environment.applyConfig = { [config] in config }
        let screens = Screens(environment)
        await screens.cleanup.scan()
        await screens.cleanup.review()
        guard case .confirming = screens.cleanup.phase else {
            Issue.record("no question was asked")
            return
        }

        await screens.smart.scan()

        guard case .found(_, 1, true) = screens.smart.status(of: .projects) else {
            Issue.record("\(screens.smart.status(of: .projects))")
            return
        }
        #expect(screens.smart.coverage == .partial)
        #expect(screens.smart.isFromBefore(.projects) && !screens.smart.isFromBefore(.junk))
    }

    @Test func aRefusedCleanupIsNotCalledDone() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        final class Flag: @unchecked Sendable { var isOpen = false }
        let browser = Flag()
        var environment = box.environment
        environment.isRunning = { _ in browser.isOpen }
        let state = AppState(environment: environment)
        await state.smart.scan()
        await state.reviewJunk()
        browser.isOpen = true

        await state.junk.confirm()

        #expect(box.exists("home/Library/Caches/Firefox/Profiles/a/cache2/data"))
        #expect(state.smart.status(of: .junk) == .cleaned(whole: false))
        #expect(SmartText.value(.cleaned(whole: false)) == "Com pendências")
    }

    @Test func aFinishedCleanupIsNotAFailure() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.file("home/Library/Caches/Firefox/Profiles/a/cache2/data", String(repeating: "x", count: 1_500_000))
        let state = AppState(environment: box.environment)
        await state.smart.scan()
        await state.reviewJunk()
        await state.junk.confirm()
        #expect(state.smart.total == 0 && state.smart.coverage == .afterCleaning)
        #expect(SmartText.headline(total: 0, .afterCleaning) != SmartText.headline(total: 0, .partial))
    }

    @Test func theTrashIsOldAfterSomethingIsRemoved() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        let state = AppState(environment: box.environment)
        await state.smart.scan()
        guard case .found = state.smart.status(of: .trash) else {
            Issue.record("the Trash was not measured")
            return
        }
        await state.reviewJunk()
        await state.junk.confirm()
        #expect(state.smart.status(of: .trash) == .outdated)
        await state.trash.scan()
        guard case .found = state.smart.status(of: .trash) else {
            Issue.record("measuring again must count")
            return
        }
    }

    @Test func choicesMadeOnOtherScreensAreKept() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        try box.looseProject("loose")
        let screens = Screens(box.environment)
        await screens.cleanup.scan()
        await screens.junk.scan()
        await screens.files.scan()
        await screens.duplicates.scan()
        let projects = try #require(screens.cleanup.plan).candidates
        screens.cleanup.set(projects, selected: true)
        screens.junk.set(try #require(screens.junk.found).caches.items, selected: false)
        let file = try #require(screens.files.result?.files.first)
        screens.files.set(file, selected: true)
        let group = try #require(screens.duplicates.result?.groups.first)
        screens.duplicates.set(group, selected: true)

        await screens.smart.scan()

        #expect(screens.cleanup.selectedCandidates.count == 2 && projects.count == 2)
        #expect(screens.junk.selectedCount == 0)
        #expect(screens.files.selection == [file.path] && screens.duplicates.selection == [group.id])
        for step in [SmartScanModel.Step.projects, .junk, .largeFiles, .duplicates] {
            #expect(screens.smart.isFromBefore(step))
        }
        #expect(!screens.smart.isFromBefore(.trash))
    }

    @Test func aResultNobodyTouchedIsMeasuredAgain() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        let screens = Screens(box.environment)
        await screens.smart.scan()
        await screens.smart.scan()
        for step in SmartScanModel.Step.allCases { #expect(!screens.smart.isFromBefore(step)) }
    }

    @Test func aSearchRunningOnItsOwnScreenGoesOn() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        let reads = Reads()
        var environment = box.environment
        let config = environment.scanConfig
        environment.scanConfig = {
            reads.note()
            return try config()
        }
        let screens = Screens(environment)
        var smart: Task<Void, Never>?
        reads.at(1) {
            #expect(screens.cleanup.phase == .scanning)
            smart = Task { await screens.smart.scan() }
        }
        await screens.cleanup.scan()
        await smart?.value
        #expect(screens.cleanup.search?.isCancelled == false)
        #expect(screens.cleanup.plan?.candidates.count == 1)
    }

    @Test func givingUpStopsTheSearchOfProjects() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.project("app")
        for cancels in [true, false] {
            let reads = Reads()
            var environment = box.environment
            let config = environment.scanConfig
            environment.scanConfig = {
                reads.note()
                return try config()
            }
            let model = CleanupModel(environment: environment)
            reads.at(1) {
                #expect(model.phase == .scanning)
                if cancels { model.cancel() } else { model.reset() }
            }
            await model.scan()
            #expect(model.search?.isCancelled == true)
            #expect(model.phase == .idle && model.errorMessage == nil)
        }
    }

    /// Closed to reading, and with a Git that does not answer.
    @Test func aProjectThatCouldNotBeCheckedIsSaid() async throws {
        for breaks in ["modules", "git"] {
            let box = try Sandbox()
            let modules = box.url("work/loose/node_modules").path
            defer {
                chmod(modules, 0o755)
                box.remove()
            }
            if breaks == "git" {
                try box.project("app")
                try box.file("work/app/.git/config", "[core\n broken")
            } else {
                try box.looseProject("loose")
                try #require(chmod(modules, 0) == 0)
            }
            let screens = Screens(box.environment)
            await screens.smart.scan()
            #expect(screens.smart.status(of: .projects) == .found(size: 0, count: 0, incomplete: true), "\(breaks)")
        }
    }

    @Test func aChoiceUndoneOrMovedDoesNotHoldTheSearch() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        let state = AppState(environment: box.environment)
        await state.smart.scan()
        let caches = try #require(state.junk.found).caches.items
        let chosen = state.junk.selectedItems
        state.junk.set(caches, selected: false)
        #expect(state.junk.isEdited)
        state.junk.set(chosen, selected: true)
        #expect(!state.junk.isEdited)

        // The copy that stays was picked, and the other one went.
        let group = try #require(state.duplicates.result?.groups.first)
        state.duplicates.keep(group.files[1], in: group)
        #expect(state.duplicates.hasChoice)
        state.duplicates.set(group, selected: true)
        await state.duplicates.review()
        await state.duplicates.confirm()
        state.duplicates.backToResults()
        #expect(!state.duplicates.hasChoice)

        await state.smart.scan()
        #expect(!state.smart.isFromBefore(.junk) && !state.smart.isFromBefore(.duplicates))
        #expect(!state.smart.hasOldTotal)
    }

    @Test func aTotalThatWasLeftAloneSaysSo() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        let screens = Screens(box.environment)
        await screens.junk.scan()
        screens.junk.set(try #require(screens.junk.found).caches.items, selected: false)
        await screens.smart.scan()
        #expect(screens.smart.hasOldTotal)
        #expect(SmartText.gap(total: 1, .complete, old: true).contains("anterior"))
        #expect(SmartText.summary(screens.smart).contains("anterior"))
    }

    @Test func whatWasOnlyRefusedDoesNotChangeTheTrash() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        final class Flag: @unchecked Sendable { var isOpen = false }
        let browser = Flag()
        var environment = box.environment
        environment.isRunning = { _ in browser.isOpen }
        let state = AppState(environment: environment)
        await state.smart.scan()
        await state.reviewJunk()
        browser.isOpen = true
        await state.junk.confirm()
        guard case .found = state.smart.status(of: .trash) else {
            Issue.record("\(state.smart.status(of: .trash))")
            return
        }
    }

    @Test func theCopiesOfOneFileBeingChosenAreNotADeadEnd() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        let screens = Screens(box.environment)
        await screens.files.scan()
        await screens.duplicates.scan()
        let group = try #require(screens.duplicates.result?.groups.first)
        await screens.duplicates.scan(for: URL(fileURLWithPath: group.files[0].path))
        let copies = try #require(screens.duplicates.result?.groups.first)
        screens.duplicates.set(copies, selected: true)
        await screens.smart.scan()
        #expect(screens.smart.status(of: .duplicates) == .inUse)
    }
}
