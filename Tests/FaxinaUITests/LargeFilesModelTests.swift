import Foundation
import Testing

@testable import FaxinaCore
@testable import FaxinaUI

@MainActor @Suite struct LargeFilesModelTests {
    private func model(_ box: Sandbox) throws -> LargeFilesModel {
        let text = String(repeating: "x", count: 100_000)
        try box.file("home/Docs/a.mov", text)
        try box.file("home/Docs/b.zip", text + text)
        return LargeFilesModel(environment: box.environment, scannedSize: 50_000)
    }

    @Test func nothingComesChosen() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let model = try model(box)

        await model.scan()

        #expect(model.errorMessage == nil)
        #expect(model.phase == .results)
        #expect(model.result?.files.count == 2)
        #expect(model.selection.isEmpty)
        // And with nothing chosen there is nothing to ask.
        await model.review()
        #expect(model.phase == .results)
    }

    @Test func movesOnlyWhatWasChosenAndConfirmed() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let model = try model(box)
        await model.scan()
        let chosen = try #require(model.result?.files.first { $0.kind == .video })
        model.set(chosen, selected: true)

        await model.review()
        guard case .confirming(let review) = model.phase else {
            Issue.record("not asking: \(model.phase)")
            return
        }
        #expect(review.items == [chosen])
        #expect(box.exists("home/Docs/a.mov"))

        await model.confirm()

        guard case .done(_, let results, stoppedEarly: false) = model.phase else {
            Issue.record("not done: \(model.phase)")
            return
        }
        guard case .trashed = try #require(results.first).outcome, results.count == 1 else {
            Issue.record("not trashed: \(results.map(\.outcome))")
            return
        }
        #expect(!box.exists("home/Docs/a.mov"))
        #expect(box.exists("home/Docs/b.zip"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: box.url("trash").path).count == 1)
        model.backToResults()
        #expect(model.result?.files.map(\.kind) == [.archive])
        #expect(model.selection.isEmpty)
    }

    @Test func confirmingWithoutTheQuestionDoesNothing() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let model = try model(box)
        await model.scan()
        let file = try #require(model.result?.files.first)
        model.set(file, selected: true)

        await model.confirm()
        #expect(model.phase == .results)

        await model.review()
        model.cancel()
        await model.confirm()
        #expect(model.phase == .results)
        #expect(box.exists("home/Docs/a.mov") && box.exists("home/Docs/b.zip"))
    }

    @Test func aFolderProtectedDuringTheQuestionIsRespected() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let model = try model(box)
        await model.scan()
        model.set(try #require(model.result?.files.first), selected: true)
        await model.review()
        box.protected.paths = [box.url("home/Docs").path]

        await model.confirm()

        #expect(model.phase == .results)
        #expect(model.errorMessage != nil)
        #expect(box.exists("home/Docs/a.mov") && box.exists("home/Docs/b.zip"))
    }

    @Test func aHistoryThatFailsKeepsEveryFileAndSaysSo() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let model = try model(box)
        await model.scan()
        for file in model.result?.files ?? [] { model.set(file, selected: true) }
        await model.review()
        try FileManager.default.createDirectory(
            at: box.url("history.jsonl"), withIntermediateDirectories: true)

        await model.confirm()

        guard case .done(let review, let results, stoppedEarly: true) = model.phase else {
            Issue.record("not stopped: \(model.phase)")
            return
        }
        #expect(results.isEmpty)
        #expect(LargeFilesModel.kept(review, results).count == 2)
        #expect(model.errorMessage != nil)
        #expect(box.exists("home/Docs/a.mov") && box.exists("home/Docs/b.zip"))
    }

    @Test func stoppingKeepsTheFilesNotReached() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        _ = try model(box)
        @MainActor final class Holder { var model: LargeFilesModel? }
        let holder = Holder()
        var environment = box.environment
        let trash = environment.trash
        environment.trash = { url in
            // The first file is on its way when the button is pressed.
            DispatchQueue.main.sync { MainActor.assumeIsolated { holder.model?.stop() } }
            return try trash(url)
        }
        let model = LargeFilesModel(environment: environment, scannedSize: 50_000)
        holder.model = model
        await model.scan()
        for file in model.result?.files ?? [] { model.set(file, selected: true) }
        await model.review()

        await model.confirm()

        guard case .done(let review, let results, stoppedEarly: true) = model.phase else {
            Issue.record("not stopped: \(model.phase)")
            return
        }
        #expect(results.count == 1)
        #expect(LargeFilesModel.kept(review, results).count == 1)
        #expect(model.result?.files.count == 1)
    }

    /// The configuration is read right after the phase changes, on the main actor:
    /// the exact moment to give up, without depending on how fast the disk is.
    @Test func whatWasCancelledNeverShowsUpLater() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        _ = try model(box)
        @MainActor final class Holder {
            var model: LargeFilesModel?
            var interrupt: (LargeFilesModel) -> Void = { _ in }
        }
        let holder = Holder()
        var environment = box.environment
        let (scanConfig, applyConfig) = (environment.scanConfig, environment.applyConfig)
        environment.scanConfig = {
            MainActor.assumeIsolated { if let model = holder.model { holder.interrupt(model) } }
            return try scanConfig()
        }
        environment.applyConfig = {
            MainActor.assumeIsolated { if let model = holder.model { holder.interrupt(model) } }
            return try applyConfig()
        }
        let model = LargeFilesModel(environment: environment, scannedSize: 50_000)
        holder.model = model

        holder.interrupt = { model in
            #expect(model.phase == .scanning)
            model.cancel()
        }
        await model.scan()
        #expect(model.phase == .idle)
        #expect(model.result == nil)
        #expect(model.errorMessage == nil)

        holder.interrupt = { _ in }
        await model.scan()
        model.set(try #require(model.result?.files.first), selected: true)
        holder.interrupt = { model in
            #expect(model.phase == .checking)
            model.reset()
        }
        await model.review()
        #expect(model.phase == .idle)
        await model.confirm()
        #expect(model.phase == .idle)
        #expect(box.exists("home/Docs/a.mov") && box.exists("home/Docs/b.zip"))
    }

    @Test func filtersCombine() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let now = Date()
        func file(_ name: String, _ size: Int64, days: Double, used: Double? = nil) -> FoundFile {
            FoundFile(
                path: "/" + name, size: size, length: size, modified: now.addingTimeInterval(-days * 86_400),
                lastUsed: used.map { now.addingTimeInterval(-$0 * 86_400) }, kind: FileKind.of(name), device: 1,
                inode: 1, sharesSpace: false)
        }
        let files = [
            file("old.mov", 600_000_000, days: 400), file("opened.mov", 600_000_000, days: 400, used: 2),
            file("small.mov", 60_000_000, days: 400), file("old.zip", 600_000_000, days: 400),
        ]
        let model = LargeFilesModel(environment: box.environment)
        #expect(model.filtered(files, now: now).count == 3)
        model.kind = .video
        model.age = .year
        #expect(model.filtered(files, now: now).map(\.path) == ["/old.mov"])
        model.minimumSize = .fifty
        #expect(model.filtered(files, now: now).map(\.path) == ["/old.mov", "/small.mov"])

        // Changed yesterday by a program that never "opened" it.
        let working = file("vm.mov", 600_000_000, days: 1, used: 800)
        #expect(model.filtered([working], now: now).isEmpty)
        #expect(FileText.age(working, now: now) == "alterado há 1 dia")

        #expect(FileText.age(files[0], now: now).hasPrefix("alterado há 1 ano"))
        #expect(FileText.age(files[1], now: now) == "sem abrir há 2 dias")
    }
}
