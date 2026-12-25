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
        #expect(screens.smart.isTotalComplete)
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
        #expect(state.smart.status(of: .junk) == .cleaned)
        #expect(state.smart.total == before - junk && !state.smart.isTotalComplete)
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

        #expect(screens.smart.isTotalComplete)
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
        #expect(screens.smart.total > 0 && !screens.smart.isTotalComplete)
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
        #expect(!screens.smart.isTotalComplete)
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
        #expect(SmartText.headline(total: 0, complete: screens.smart.isTotalComplete) == "Não deu para medir tudo")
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
        #expect(SmartScanModel.size(of: junk, outside: []) == 30)
        #expect(SmartScanModel.size(of: junk, outside: ["/h/Downloads/app/node_modules"]) == 20)
    }

    @Test func saysNothingOnlyWhenEverythingWasRead() {
        #expect(SmartText.value(.found(size: 0, count: 0, incomplete: false)) == "Nada")
        #expect(SmartText.value(.found(size: 0, count: 0, incomplete: true)) == "Não deu para ver tudo")
        #expect(SmartText.headline(total: 0, complete: true).hasPrefix("Nada para limpar"))
        #expect(!SmartText.detail(.trash, .found(size: 0, count: 0, incomplete: true)).contains("Vazias"))
        #expect(SmartText.gap(total: 1, complete: true).isEmpty && !SmartText.gap(total: 1, complete: false).isEmpty)
        let now = Date()
        #expect(SmartText.when(now, now: now).hasPrefix("Verificado hoje às "))
        #expect(SmartText.when(now.addingTimeInterval(-3 * 86_400), now: now).hasPrefix("Verificado em "))
    }
}
