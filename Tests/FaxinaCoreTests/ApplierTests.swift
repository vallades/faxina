import Foundation
import Testing

@testable import FaxinaCore

/// A scan sandbox plus what `apply` needs. The "Trash" is a folder inside the
/// sandbox: tests never touch the real one.
private struct ApplySandbox {
    let scan: ScanSandbox
    let history: HistoryStore

    init() throws {
        scan = try ScanSandbox()
        try FileManager.default.createDirectory(atPath: scan.path("trash"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: scan.path("work"), withIntermediateDirectories: true)
        history = HistoryStore(fileURL: URL(fileURLWithPath: scan.path("history.jsonl")))
    }

    func remove() { scan.remove() }
    func path(_ relative: String) -> String { scan.path(relative) }
    func exists(_ relative: String) -> Bool { FileManager.default.fileExists(atPath: path(relative)) }

    func config(roots: [String] = ["work"], protected: [String] = []) -> Config {
        Config(
            roots: roots.map { path($0) }, protectedPaths: protected.map { path($0) },
            idleDays: 30, rules: ScanSandbox.rules)
    }

    /// An idle npm project inside its own repository, with `node_modules` ignored:
    /// the case that is deleted for good.
    func repositoryProject(_ relative: String = "work/app") throws {
        try scan.npmProject(relative)
        try scan.file(relative + "/.gitignore", "node_modules/\n")
        try scan.git(relative, "init", "-q")
        try scan.git(relative, "add", "-A")
        try scan.git(relative, "commit", "-q", "-m", "test")
        try age(relative + "/.git/logs/HEAD")
    }

    func age(_ relative: String, days: Double = 100) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-days * 86_400)], ofItemAtPath: path(relative))
    }

    /// Taken after the files exist, as a real plan is.
    func plan(roots: [String] = ["work"]) async throws -> Plan {
        try scan.ageDirectories()
        return try await DependencyScanner(config: config(roots: roots)).scan()
    }

    func applier(roots: [String] = ["work"], protected: [String] = []) -> Applier {
        let trash = URL(fileURLWithPath: path("trash"), isDirectory: true)
        return Applier(
            config: config(roots: roots, protected: protected), history: history,
            remover: Remover(trash: { url in
                let destination = trash.appendingPathComponent(UUID().uuidString)
                try FileManager.default.moveItem(at: url, to: destination)
                return destination
            }))
    }
}

@Suite struct ApplierTests {
    private let modules = "work/app/node_modules"

    @Test func deletesWhatCanBeRecreatedAndRecordsIt() async throws {
        let box = try ApplySandbox()
        defer { box.remove() }
        try box.repositoryProject()

        let applier = box.applier()
        let review = try await applier.review(box.plan())
        #expect(review.items.map(\.action) == [.delete])
        #expect(review.refused.isEmpty)
        #expect(box.exists(modules), "reviewing changes nothing")
        #expect(try box.history.entries().isEmpty)

        let results = try await applier.apply(review)

        #expect(results.map(\.outcome) == [.deleted])
        #expect(!box.exists(modules))
        #expect(box.exists("work/app/package.json"))
        #expect(box.exists("work/app/index.js"))
        #expect(try box.history.entries().map(\.outcome) == [.started, .deleted])
    }

    @Test func whatCannotBeRecreatedForSureGoesToTheTrash() async throws {
        let box = try ApplySandbox()
        defer { box.remove() }
        // Outside Git: nothing confirms the folder is ignored.
        try box.scan.npmProject("work/loose")
        try box.scan.npmProject("work/unlocked", lockfile: nil)

        let applier = box.applier()
        let review = try await applier.review(box.plan())
        #expect(review.items.map(\.action) == [.trash, .trash])
        let results = try await applier.apply(review)

        for result in results {
            guard case .trashed(let destination?) = result.outcome else {
                Issue.record("not trashed: \(result.outcome)")
                continue
            }
            #expect(FileManager.default.fileExists(atPath: destination + "/dep/index.js"))
        }
        #expect(!box.exists("work/loose/node_modules"))
        #expect(!box.exists("work/unlocked/node_modules"))
    }

    @Test func aPlanCannotPointAnywhereElse() async throws {
        let box = try ApplySandbox()
        defer { box.remove() }
        try box.repositoryProject()
        try box.scan.file("work/app/src/main.js")
        try box.scan.file("outside/keep.txt")

        var plan = try await box.plan()
        let real = try #require(plan.candidates.first)
        for target in ["work/app/src", "outside", "work", "work/app"] {
            var forged = real
            forged.path = box.path(target)
            forged.identity = try PathGuard.identity(of: URL(fileURLWithPath: forged.path))
            plan.candidates.append(forged)
        }
        plan.candidates.removeFirst()
        plan.roots = [box.path("")]

        let review = try await box.applier().review(plan)

        #expect(review.items.isEmpty)
        #expect(review.refused.count == 4)
    }

    @Test func aForgedActionNeverMakesRemovalMoreDestructive() async throws {
        let box = try ApplySandbox()
        defer { box.remove() }
        try box.scan.npmProject("work/unlocked", lockfile: nil)

        var plan = try await box.plan()
        plan.candidates[0].action = .delete
        plan.candidates[0].risk = .low

        let review = try await box.applier().review(plan)

        #expect(review.items.map(\.action) == [.trash])
    }

    @Test func currentRootsAndProtectedPathsDecide() async throws {
        let box = try ApplySandbox()
        defer { box.remove() }
        try box.repositoryProject()
        let plan = try await box.plan()

        let elsewhere = try await box.applier(roots: ["trash"]).review(plan)
        #expect(elsewhere.items.isEmpty)
        for protected in [modules, "work/app", "work", modules + "/dep"] {
            let review = try await box.applier(protected: [protected]).review(plan)
            #expect(review.items.isEmpty, "\(protected)")
            #expect(review.refused.count == 1, "\(protected)")
        }
        #expect(box.exists(modules + "/dep/index.js"))
    }

    @Test func aDeepChangeAfterTheScanKeepsTheFolder() async throws {
        let box = try ApplySandbox()
        defer { box.remove() }
        try box.repositoryProject()
        let plan = try await box.plan()
        try box.scan.file(modules + "/dep/local-patch.js", "edited")

        let review = try await box.applier().review(plan)

        #expect(review.items.isEmpty)
        #expect(box.exists(modules + "/dep/local-patch.js"))
    }

    @Test func aChangeWhileWaitingForConfirmationKeepsTheFolder() async throws {
        let box = try ApplySandbox()
        defer { box.remove() }
        try box.repositoryProject()
        let applier = box.applier()
        let review = try await applier.review(box.plan())
        #expect(review.items.count == 1)
        try box.scan.file(modules + "/dep/late.js", "new")

        let results = try await applier.apply(review)

        guard case .refused = results.first?.outcome else {
            Issue.record("\(results)")
            return
        }
        #expect(box.exists(modules + "/dep/late.js"))
        #expect(try box.history.entries().isEmpty)
    }

    @Test func filesAddedToGitAfterTheReviewKeepTheFolder() async throws {
        let box = try ApplySandbox()
        defer { box.remove() }
        try box.repositoryProject()
        let applier = box.applier()
        let review = try await applier.review(box.plan())
        #expect(review.items.count == 1)
        try box.scan.git("work/app", "add", "-f", "node_modules/dep/index.js")

        let results = try await applier.apply(review)

        guard case .refused = results.first?.outcome else {
            Issue.record("\(results)")
            return
        }
        #expect(box.exists(modules + "/dep/index.js"))
    }

    @Test func recentWorkInTheRepositoryKeepsTheFolder() async throws {
        let box = try ApplySandbox()
        defer { box.remove() }
        try box.repositoryProject()
        let plan = try await box.plan()
        // Uncommitted change to a tracked file.
        try box.scan.file("work/app/index.js", "changed", ageDays: 0)

        let review = try await box.applier().review(plan)

        #expect(review.items.isEmpty)
        #expect(box.exists(modules))
    }

    @Test func uncommittedWorkInALinkedWorktreeKeepsTheMainCheckout() async throws {
        let box = try ApplySandbox()
        defer { box.remove() }
        try box.repositoryProject()
        try box.scan.git("work/app", "worktree", "add", "-q", box.path("linked"), "-b", "side")
        for name in ["index.js", "package.json", "package-lock.json", ".gitignore"] {
            try box.age("linked/" + name)
        }
        try box.age("work/app/.git/logs/HEAD")
        try box.age("work/app/.git/worktrees/linked/logs/HEAD")
        let plan = try await box.plan()
        #expect(plan.candidates.count == 1)
        try box.scan.file("linked/index.js", "work in progress", ageDays: 0)

        let review = try await box.applier().review(plan)

        #expect(review.items.isEmpty)
        #expect(box.exists(modules))
    }

    @Test func aFolderSwappedForALinkIsNeverFollowed() async throws {
        let box = try ApplySandbox()
        defer { box.remove() }
        try box.repositoryProject()
        try box.scan.file("outside/precious.txt")
        let applier = box.applier()
        let review = try await applier.review(box.plan())

        try FileManager.default.moveItem(atPath: box.path(modules), toPath: box.path("moved"))
        try box.scan.link(modules, to: "outside")
        let results = try await applier.apply(review)

        guard case .refused = results.first?.outcome else {
            Issue.record("\(results)")
            return
        }
        #expect(box.exists("outside/precious.txt"))
    }

    @Test func aParentSwappedForALinkIsNeverFollowed() async throws {
        let box = try ApplySandbox()
        defer { box.remove() }
        try box.repositoryProject()
        let applier = box.applier()
        let review = try await applier.review(box.plan())

        // The very same folder, now reached through a link.
        try FileManager.default.moveItem(atPath: box.path("work/app"), toPath: box.path("elsewhere"))
        try box.scan.link("work/app", to: "elsewhere")
        let results = try await applier.apply(review)

        guard case .refused = results.first?.outcome else {
            Issue.record("\(results)")
            return
        }
        #expect(box.exists("elsewhere/node_modules/dep/index.js"))
    }

    @Test func aProcessWorkingInTheProjectKeepsTheFolder() async throws {
        let box = try ApplySandbox()
        defer { box.remove() }
        try box.repositoryProject()
        let plan = try await box.plan()

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["60"]
        process.currentDirectoryURL = URL(fileURLWithPath: box.path("work/app"), isDirectory: true)
        try process.run()
        // No `waitUntilExit`: after an `await` the test may be on another
        // thread, where Foundation never gets the notification.
        defer { process.terminate() }

        let review = try await box.applier().review(plan)

        #expect(review.items.isEmpty)
        #expect(review.refused.first?.reason.contains("\(process.processIdentifier)") == true, "\(review.refused)")
        #expect(box.exists(modules))
    }

    @Test func nothingIsRemovedWhenItCannotBeRecorded() async throws {
        let box = try ApplySandbox()
        defer { box.remove() }
        try box.repositoryProject()
        // A folder where the history file should be.
        try FileManager.default.createDirectory(at: box.history.fileURL, withIntermediateDirectories: true)
        let applier = box.applier()
        let review = try await applier.review(box.plan())

        await #expect(throws: ApplyError.self) { try await applier.apply(review) }
        #expect(box.exists(modules + "/dep/index.js"))
    }

    @Test func aHistoryThatStopsWorkingStillSaysWhatWasDone() async throws {
        let box = try ApplySandbox()
        defer { box.remove() }
        try box.scan.npmProject("work/loose")
        try box.scan.npmProject("work/other")
        let history = box.history.fileURL
        let trash = URL(fileURLWithPath: box.path("trash"), isDirectory: true)
        // The history breaks between acting and recording the result.
        let applier = Applier(
            config: box.config(), history: box.history,
            remover: Remover(trash: { url in
                let destination = trash.appendingPathComponent(UUID().uuidString)
                try FileManager.default.moveItem(at: url, to: destination)
                try FileManager.default.removeItem(at: history)
                try FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
                return destination
            }))
        let review = try await applier.review(box.plan())
        #expect(review.items.count == 2)

        await #expect {
            try await applier.apply(review)
        } throws: { error in
            guard case ApplyError.historyUnavailable(_, let done) = error, done.count == 1,
                case .trashed = done[0].outcome
            else { return false }
            return true
        }
        let left = ["work/loose/node_modules", "work/other/node_modules"].filter(box.exists)
        #expect(left.count == 1, "the second folder is not touched")
    }

    @Test(arguments: [true, false])
    func cleaningOneFolderDoesNotMakeTheProjectLookActive(permanently: Bool) async throws {
        let box = try ApplySandbox()
        defer { box.remove() }
        if permanently {
            try box.repositoryProject()
        } else {
            try box.scan.npmProject("work/app")
        }
        let applier = box.applier()
        let plan = try await box.plan()
        let results = try await applier.apply(try await applier.review(plan))
        #expect(results.count == 1)
        // The dependencies come back into another project folder; the one cleaned
        // above must still count as idle.
        let activity = ProjectActivity.measure(
            directory: box.path("work/app"), rules: RuleIndex(ScanSandbox.rules),
            activeSince: Date().addingTimeInterval(-30 * 86_400))
        #expect(try #require(activity.newest) < Date().addingTimeInterval(-90 * 86_400))
    }

    @Test func aPlanFromTheFutureIsRefused() async throws {
        let box = try ApplySandbox()
        defer { box.remove() }
        try box.repositoryProject()
        var plan = try await box.plan()
        plan.createdAt = Date().addingTimeInterval(3600)

        let applier = box.applier()
        await #expect(throws: ApplyError.planFromTheFuture) { try await applier.review(plan) }
        #expect(box.exists(modules))
    }

    @Test func theLockfileRemovedWhileConfirmingIsNoticed() async throws {
        let box = try ApplySandbox()
        defer { box.remove() }
        try box.repositoryProject()
        let applier = box.applier()
        let review = try await applier.review(box.plan())
        #expect(review.items.map(\.action) == [.delete])
        try FileManager.default.removeItem(atPath: box.path("work/app/package-lock.json"))

        let results = try await applier.apply(review)

        guard case .refused = results.first?.outcome else {
            Issue.record("\(results)")
            return
        }
        #expect(box.exists(modules + "/dep/index.js"))
    }
}
