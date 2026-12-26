import FaxinaCore
import Foundation
import Testing

@testable import FaxinaUI

/// Waits for `condition`, and fails instead of waiting forever.
@MainActor func eventually(_ condition: () -> Bool) async throws {
    let limit = ContinuousClock.now + .seconds(20)
    while !condition() {
        try #require(ContinuousClock.now < limit, "waited too long")
        await Task.yield()
    }
}

/// Fake projects in a throwaway folder. The "Trash" is a folder inside it:
/// tests never touch the real one, nor the user's configuration and history.
struct Sandbox: Sendable {
    let root: URL
    /// What the configuration protects, changeable while a test runs.
    final class Protected: @unchecked Sendable {
        var paths: [String] = []
    }
    let protected = Protected()

    init() throws {
        let base = ProcessInfo.processInfo.environment["FAXINA_TEST_DIR"].flatMap { $0.isEmpty ? nil : $0 }
            .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory
        let folder = base.appendingPathComponent("faxina-ui-\(UUID().uuidString).noindex", isDirectory: true)
        for name in ["work", "trash"] {
            try FileManager.default.createDirectory(
                at: folder.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        // The scan reports physical paths. Foundation leaves `/var` unresolved
        // in the system temporary folder, so ask the system.
        let physical = try #require(realpath(folder.path, nil))
        defer { free(physical) }
        root = URL(fileURLWithPath: String(cString: physical), isDirectory: true)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
    func url(_ relative: String) -> URL { root.appendingPathComponent(relative) }
    func exists(_ relative: String) -> Bool { FileManager.default.fileExists(atPath: url(relative).path) }

    func file(_ relative: String, _ text: String = "x") throws {
        let target = url(relative)
        try FileManager.default.createDirectory(
            at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: target)
    }

    /// `node_modules` ignored, with a lockfile, in a repository: deleted for good.
    func project(_ name: String) throws {
        let folder = "work/" + name
        try file(folder + "/package.json", "{}")
        try file(folder + "/package-lock.json", "{}")
        try file(folder + "/.gitignore", "node_modules/\n")
        try file(folder + "/node_modules/dependency/index.js")
        try git(folder, "init", "-q")
        try git(folder, "add", "-A")
        try git(folder, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-q", "-m", "test")
    }

    /// Outside Git: nothing confirms it can go, so it goes to the Trash.
    func looseProject(_ name: String) throws {
        try file("work/\(name)/package.json", "{}")
        try file("work/\(name)/package-lock.json", "{}")
        try file("work/\(name)/node_modules/dependency/index.js")
    }

    private func git(_ folder: String, _ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", url(folder).path] + arguments
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
    }

    var environment: AppEnvironment {
        let rule = Rule(
            id: "node-modules", match: .init(dirName: "node_modules"),
            require: .init(siblings: ["package.json"], lockfiles: ["package-lock.json"]), action: .delete)
        let config = Config(roots: [url("work").path], protectedPaths: [], idleDays: 0, rules: [rule],
            fileRoots: [url("home/Docs").path])
        let trash = url("trash")
        var environment = AppEnvironment(
            scanConfig: { config },
            applyConfig: { [protected] in
                var current = config
                current.protectedPaths = protected.paths
                return current
            },
            plans: PlanStore(directory: url("plans")),
            history: HistoryStore(fileURL: url("history.jsonl")),
            trash: { item in
                let destination = trash.appendingPathComponent(UUID().uuidString)
                try FileManager.default.moveItem(at: item, to: destination)
                return destination
            }, home: url("home"), volumes: { [] },
            applications: url("Applications"), toolFolders: [url("bin").path], space: { DiskSpace(total: 100_000_000, free: 40_000_000) },
            // Never the real ones.
            isRunning: { _ in false }, quit: { _ in },
            monitor: .none, menuBar: MenuBarPreference(load: { true }, save: { _ in }),
            alertPreference: AlertPreference(load: { AlertLimits() }, save: { _ in }),
            noticePreference: NoticePreference(load: { NoticeSettings() }, save: { _ in }), notifier: .none,
            schedulePreference: SchedulePreference(load: { .init() }, save: { _ in }), loginItem: .none, isInUse: { false }, identity: { "teste" },
            loadSettings: { UserSettings(roots: config.roots, protectedPaths: [], idleDays: 0) },
            saveSettings: { _, _ in })
        environment.systemLibrary = url("system")
        environment.caskrooms = [url("Caskroom")]
        environment.appCopies = { _ in [] }
        environment.agents = LaunchControl(
            stop: { _, _ in true }, start: { _, _ in }, setEnabled: { _, _ in }, source: { _ in nil }, state: { .init() })
        environment.isAgentBlocked = { _ in false }
        environment.updates = .none
        return environment
    }
}

@MainActor @Suite struct CleanupModelTests {
    @Test func onlyWhatCanBeRecreatedComesChosen() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.project("app")
        try box.looseProject("loose")
        let model = CleanupModel(environment: box.environment)

        await model.scan()

        #expect(model.errorMessage == nil)
        #expect(model.plan?.candidates.count == 2)
        #expect(model.selectedCandidates.map(\.path) == [box.url("work/app/node_modules").path])
    }

    @Test func nothingHappensWithoutTheConfirmationStep() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.project("app")
        let model = CleanupModel(environment: box.environment)
        await model.scan()

        await model.confirm()

        #expect(box.exists("work/app/node_modules"))
        guard case .results = model.phase else { Issue.record("stayed on the results"); return }
    }

    @Test func cleansOnlyWhatWasChosenAfterConfirming() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.project("app")
        try box.project("other")
        try box.looseProject("loose")
        let model = CleanupModel(environment: box.environment)
        await model.scan()
        let candidates = try #require(model.plan?.candidates)
        model.set(candidates, selected: true)
        model.set(candidates.filter { $0.projectPath.hasSuffix("/other") }, selected: false)

        await model.review()
        guard case .confirming(_, let review) = model.phase else { Issue.record("asks first"); return }
        #expect(review.items.map(\.action).sorted { $0.rawValue < $1.rawValue } == [.delete, .trash])
        #expect(box.exists("work/app/node_modules"), "checking changes nothing")

        await model.confirm()

        guard case .done(_, _, let results, false) = model.phase else { Issue.record("finishes"); return }
        #expect(results.count == 2)
        #expect(!box.exists("work/app/node_modules"))
        #expect(!box.exists("work/loose/node_modules"))
        #expect(box.exists("work/other/node_modules"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: box.url("trash").path).count == 1)

        let history = HistoryModel(environment: box.environment)
        history.load()
        #expect(history.entries.map(\.outcome).count == 2)
    }

    @Test func waitsWhileAnotherScreenIsRemoving() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.project("app")
        let model = CleanupModel(environment: box.environment)
        await model.scan()
        await model.review()

        model.isBlocked = { true }
        await model.confirm()

        #expect(model.errorMessage == FileMoveModel.blockedMessage)
        #expect(box.exists("work/app/node_modules"))
        guard case .results = model.phase else { Issue.record("back to the results"); return }
        await model.review()
        guard case .results = model.phase else { Issue.record("does not even check"); return }
    }

    @Test func chosenFoldersWithoutAResultAreListedAsKept() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.project("app")
        try box.project("changed")
        let model = CleanupModel(environment: box.environment)
        await model.scan()
        try box.file("work/changed/node_modules/dependency/new.js")
        await model.review()
        await model.confirm()

        guard case .done(_, let review, let results, false) = model.phase else {
            Issue.record("finishes")
            return
        }
        #expect(CleanupModel.kept(review, results).map(\.path) == [box.url("work/changed/node_modules").path])
        #expect(CleanupModel.kept(review, []).count == 2, "stopped before the first one")
        #expect(box.exists("work/changed/node_modules"))
    }

    @Test func aFolderProtectedWhileTheQuestionIsOpenIsKept() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.project("app")
        let model = CleanupModel(environment: box.environment)
        await model.scan()
        await model.review()

        box.protected.paths = [box.url("work/app").path]
        await model.confirm()

        #expect(box.exists("work/app/node_modules"))
        #expect(model.errorMessage != nil)
        guard case .results = model.phase else { Issue.record("asks again"); return }
    }

    @Test func cancellingTheQuestionKeepsEverything() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.project("app")
        let model = CleanupModel(environment: box.environment)
        await model.scan()
        await model.review()

        model.cancel()
        await model.confirm()

        #expect(box.exists("work/app/node_modules"))
        guard case .results = model.phase else { Issue.record("back to the results"); return }
    }
}

@MainActor @Suite struct SettingsModelTests {
    private final class Store: @unchecked Sendable {
        var current = UserSettings(roots: ["/work"], protectedPaths: ["/keep"], idleDays: 30)
        var refuses = false
    }

    private func model(_ store: Store) -> SettingsModel {
        var environment = AppEnvironment.live
        environment.loadSettings = { store.current }
        environment.saveSettings = { new, previous in
            if store.refuses || previous != store.current { throw ConfigError.invalidValue("recusado") }
            store.current = new
        }
        let model = SettingsModel(environment: environment)
        model.load()
        return model
    }

    @Test func changesAreSavedAndKeepTheRest() {
        let store = Store()
        let model = model(store)
        var changes = 0
        model.onChange = { changes += 1 }

        model.addRoots([URL(fileURLWithPath: "/more"), URL(fileURLWithPath: "/work")])
        model.setIdleDays(5)

        #expect(store.current == UserSettings(roots: ["/work", "/more"], protectedPaths: ["/keep"], idleDays: 5))
        #expect(changes == 2)
    }

    @Test func nothingChangesWhileCleaning() {
        let store = Store()
        let model = model(store)
        model.isLocked = { true }

        model.addProtected([URL(fileURLWithPath: "/later")])

        #expect(store.current.protectedPaths == ["/keep"])
        #expect(model.errorMessage != nil)
    }

    @Test func aRefusedChangeShowsWhatIsSaved() {
        let store = Store()
        let model = model(store)
        store.refuses = true

        model.removeProtected("/keep")

        #expect(model.settings?.protectedPaths == ["/keep"])
        #expect(model.errorMessage != nil)
    }
}

extension LoginItem {
    /// No test touches the login items of this Mac.
    static let none = LoginItem(status: { .off }, set: { _ in }, openSettings: {})
}
