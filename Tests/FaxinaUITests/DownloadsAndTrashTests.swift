import Foundation
import Testing

@testable import FaxinaCore
@testable import FaxinaUI

@MainActor @Suite struct DownloadsAndTrashTests {
    private func sandbox() throws -> Sandbox {
        let box = try Sandbox()
        let content = String(repeating: "x", count: 100_000)
        for name in ["Downloads/a.mov", "Downloads/in/b.zip", "Docs/c.mov"] { try box.file("home/" + name, content) }
        return box
    }

    private func model(_ box: Sandbox) -> LargeFilesModel {
        LargeFilesModel(environment: box.environment, place: .downloads, scannedSize: 50_000)
    }

    @Test func looksOnlyInDownloadsAndMovesOnlyWhatWasChosen() async throws {
        let box = try sandbox()
        defer { box.remove() }
        let model = model(box)
        await model.scan()

        let files = try #require(model.result?.files)
        #expect(Set(files.map(\.path)) == [box.url("home/Downloads/a.mov").path, box.url("home/Downloads/in/b.zip").path])
        #expect(model.selection.isEmpty)

        model.set(try #require(files.first { $0.path.hasSuffix("a.mov") }), selected: true)
        await model.review()
        #expect(box.exists("home/Downloads/a.mov"))
        await model.confirm()

        guard case .done(_, let results, false) = model.phase else { Issue.record("\(model.phase)"); return }
        #expect(results.count == 1)
        #expect(!box.exists("home/Downloads/a.mov") && box.exists("home/Downloads/in/b.zip"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: box.url("trash").path).count == 1)
    }

    @Test func aProtectionMadeMeanwhileCounts() async throws {
        let box = try sandbox()
        defer { box.remove() }
        let model = model(box)
        await model.scan()
        for file in model.result?.files ?? [] { model.set(file, selected: true) }
        await model.review()

        box.protected.paths = [box.url("home/Downloads").path]
        await model.confirm()

        #expect(model.phase == .results && model.errorMessage != nil)
        await model.review()
        guard case .confirming(let review) = model.phase else { Issue.record("\(model.phase)"); return }
        #expect(review.items.isEmpty && review.refused.count == 2)
        #expect(box.exists("home/Downloads/a.mov"))
    }

    /// Someone may keep Downloads elsewhere, behind a link.
    @Test func aLinkedDownloadsFolderIsLookedAtWhereItIs() async throws {
        let box = try sandbox()
        defer { box.remove() }
        try FileManager.default.moveItem(at: box.url("home/Downloads"), to: box.url("home/Baixados"))
        try FileManager.default.createSymbolicLink(
            at: box.url("home/Downloads"), withDestinationURL: box.url("home/Baixados"))
        let model = model(box)
        await model.scan()
        #expect(model.result?.files.count == 2)
        for file in model.result?.files ?? [] { model.set(file, selected: true) }
        await model.review()
        guard case .confirming(let review) = model.phase else { Issue.record("\(model.phase)"); return }
        #expect(review.items.count == 2)
    }

    @Test(arguments: ["home/Library", "home", "elsewhere"])
    func aMisleadingLinkIsRefused(_ target: String) async throws {
        let box = try sandbox()
        defer { box.remove() }
        try FileManager.default.removeItem(at: box.url("home/Downloads"))
        try box.file("elsewhere/x.mov")
        try box.file("home/Library/x.mov", String(repeating: "x", count: 100_000))
        try FileManager.default.createSymbolicLink(
            at: box.url("home/Downloads"), withDestinationURL: box.url(target))
        let model = model(box)
        await model.scan()
        #expect(model.result == nil && model.errorMessage?.contains("é um link") == true)
    }

    @Test func everyFileScreenHearsWhatAnotherMoved() async throws {
        let box = try sandbox()
        defer { box.remove() }
        for name in ["one", "two"] { try box.file("home/Downloads/\(name).mov", String(repeating: "x", count: 1_500_000)) }
        try box.file("home/Docs/three.mov", String(repeating: "x", count: 1_500_000))
        let state = AppState(environment: box.environment)
        await state.downloads.scan()
        #expect(state.downloads.result?.files.count == 2)
        await state.duplicates.scan(for: box.url("home/Downloads/one.mov"))
        let group = try #require(state.duplicates.result?.groups.first)
        #expect(group.files.count == 2)

        state.duplicates.set(group, selected: true)
        await state.duplicates.review()
        await state.duplicates.confirm()
        #expect(!box.exists("home/Docs/three.mov"))

        let one = try #require(state.downloads.result?.files.first { $0.path.hasSuffix("one.mov") })
        state.downloads.set(one, selected: true)
        await state.downloads.review()
        #expect(state.downloads.lastCopies == [one.path])
        await state.downloads.confirm()
        #expect(state.duplicates.isBlocked() == false)
    }

    @Test func theTrashIsOnlyMeasured() async throws {
        let box = try sandbox()
        defer { box.remove() }
        try box.file("home/.Trash/old.mov", String(repeating: "x", count: 100_000))
        let model = TrashModel(environment: box.environment)
        await model.scan()
        guard case .results(let found, _) = model.phase else { Issue.record("\(model.phase)"); return }
        #expect(found.count == 1 && found[0].size >= 100_000)
        #expect(box.exists("home/.Trash/old.mov"))
        model.reset()
        #expect(model.phase == .idle)

        // Given up while measuring.
        let run = Task { await model.scan() }
        while model.phase == .idle { await Task.yield() }
        model.reset()
        await run.value
        #expect(model.phase == .idle && model.errorMessage == nil)
    }
}
