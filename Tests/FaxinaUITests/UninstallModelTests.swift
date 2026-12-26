import Foundation
import Testing

@testable import FaxinaCore
@testable import FaxinaUI

private final class Open: @unchecked Sendable {
    private let lock = NSLock()
    private var ids: Set<String> = []
    func contains(_ id: String) -> Bool { lock.withLock { ids.contains(id) } }
    func insert(_ id: String) { lock.withLock { _ = ids.insert(id) } }
    func remove(_ id: String) { lock.withLock { _ = ids.remove(id) } }
}

extension Sandbox {
    fileprivate func app(_ name: String, id: String) throws {
        let info = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": id, "CFBundleShortVersionString": "2.0"], format: .xml, options: 0)
        try file("Applications/\(name).app/Contents/Info.plist", String(decoding: info, as: UTF8.self))
        try file("home/Library/Caches/\(id)/data", String(repeating: "x", count: 9000))
        try file("home/Library/Application Support/\(name)/data")
        try file("home/Library/Preferences/\(id).plist")
    }

    fileprivate func fill() throws {
        try app("Estúdio", id: "org.example.studio")
        try app("Notas", id: "org.example.notes")
    }
}

@MainActor @Suite struct UninstallModelTests {
    private func item(_ model: UninstallModel, _ name: String) throws -> AppItem {
        try #require(model.found?.items.first { $0.app.name == name })
    }

    @Test func nothingComesChosenAndOnlyProofGoesAlong() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        let model = UninstallModel(environment: box.environment)
        await model.scan()
        #expect(model.phase == .results && model.errorMessage == nil && model.selected.isEmpty)
        let studio = try item(model, "Estúdio")
        #expect(studio.leftovers.count == 3 && studio.leftovers.filter(model.goesAlong).count == 2)
        await model.review()
        #expect(model.phase == .results)

        model.search = "estudio"
        #expect(model.listed.map(\.app.name) == ["Estúdio"])
        model.search = ""
        model.order = .name
        #expect(model.listed.map(\.app.name) == ["Estúdio", "Notas"])
    }

    @Test func movesOnlyWhatWasConfirmed() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        let model = UninstallModel(environment: box.environment)
        var gone: Set<String> = []
        model.onMoved = { gone = $0 }
        await model.scan()
        let studio = try item(model, "Estúdio")
        model.set(studio, selected: true)
        let cache = try #require(studio.leftovers.first { $0.kind == .cache })
        let named = try #require(studio.leftovers.first { !$0.isCertain })
        model.set(cache, goesAlong: false)
        model.set(named, goesAlong: true)

        await model.confirm()
        #expect(box.exists("Applications/Estúdio.app"))
        await model.review()
        guard case .confirming(let review) = model.phase else { return #expect(Bool(false)) }
        #expect(review.count == 3 && review.refused.isEmpty)
        #expect(box.exists("Applications/Estúdio.app"))

        await model.confirm()
        guard case .done(_, let results, stoppedEarly: false) = model.phase else { return #expect(Bool(false)) }
        #expect(results.rows.count == 3 && UninstallModel.kept(review, results).isEmpty)
        #expect(!box.exists("Applications/Estúdio.app") && !box.exists("home/Library/Application Support/Estúdio"))
        #expect(box.exists("home/Library/Caches/org.example.studio") && box.exists("Applications/Notas.app"))
        #expect(gone.count == 3 && gone.contains(named.path))
    }

    @Test func anOpenAppIsAskedToCloseAndNeverForced() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        let open = Open()
        open.insert("org.example.studio")
        open.insert("org.example.notes")
        var environment = box.environment
        environment.isRunning = { open.contains($0) }
        // Only one of them accepts.
        environment.quit = { if $0 == "org.example.studio" { open.remove($0) } }
        let model = UninstallModel(environment: environment)
        model.patience = .milliseconds(300)
        await model.scan()
        let studio = try item(model, "Estúdio"), notes = try item(model, "Notas")
        model.set(notes, selected: true)
        #expect(model.open.count == 2 && !model.canChoose(studio) && model.selected.isEmpty)
        await model.quit(studio)
        #expect(model.canChoose(studio) && model.errorMessage == nil)
        await model.quit(notes)
        #expect(!model.canChoose(notes) && model.errorMessage?.contains("continua aberto") == true)
        #expect(box.exists("Applications/Notas.app"))
    }

    @Test func aProtectionAddedWhileAskingStopsEverything() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        let model = UninstallModel(environment: box.environment)
        await model.scan()
        model.set(try item(model, "Notas"), selected: true)
        await model.review()
        box.protected.paths = [box.url("Applications").path]
        await model.confirm()
        #expect(model.phase == .results && model.errorMessage?.contains("mudou") == true)
        #expect(box.exists("Applications/Notas.app"))
    }

    @Test func onlyOneScreenActsAtATime() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        let model = UninstallModel(environment: box.environment)
        await model.scan()
        model.set(try item(model, "Notas"), selected: true)
        await model.review()
        model.isBlocked = { true }
        await model.confirm()
        #expect(model.phase == .results && model.errorMessage == FileMoveModel.blockedMessage)
        await model.review()
        #expect(model.phase == .results && box.exists("Applications/Notas.app"))
    }

    /// Taken to the Trash in the Finder, that can ask for the password.
    @Test func offersWhatStayedOfAnAppTheFinderTook() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        let model = UninstallModel(environment: box.environment)
        await model.scan()
        try FileManager.default.moveItem(at: box.url("Applications/Notas.app"), to: box.url("trash/Notas.app"))
        await model.refreshOpen()
        let notes = try item(model, "Notas")
        // It is offered, and not chosen: an update also takes the app away for a moment.
        #expect(notes.isGone && model.selected.isEmpty)
        model.set(notes, selected: true)
        await model.review()
        await model.confirm()
        #expect(!box.exists("home/Library/Caches/org.example.notes") && !box.exists("home/Library/Preferences/org.example.notes.plist"))
        #expect(box.exists("home/Library/Application Support/Notas") && box.exists("home/Library/Caches/org.example.studio"))
    }

    @Test func anAppThatComesBackIsNotChosen() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        let model = UninstallModel(environment: box.environment)
        await model.scan()
        model.set(try item(model, "Notas"), selected: true)
        let app = box.url("Applications/Notas.app"), away = box.url("trash/Notas.app")
        try FileManager.default.moveItem(at: app, to: away)
        await model.refreshOpen()
        #expect(try item(model, "Notas").isGone && model.selected.isEmpty)
        model.set(try item(model, "Notas"), selected: true)
        try FileManager.default.moveItem(at: away, to: app)
        await model.refreshOpen()
        #expect(try !item(model, "Notas").isGone && model.selected.isEmpty)
    }

    @Test func whatStayedCanBeTriedAgain() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        var environment = box.environment
        let trash = environment.trash
        let fails = Open()
        fails.insert("Caches")
        environment.trash = { url in
            if fails.contains(url.deletingLastPathComponent().lastPathComponent) { throw CocoaError(.fileWriteNoPermission) }
            return try trash(url)
        }
        let model = UninstallModel(environment: environment)
        await model.scan()
        model.set(try item(model, "Notas"), selected: true)
        await model.review()
        await model.confirm()
        #expect(model.pending.count == 1 && box.exists("home/Library/Caches/org.example.notes"))
        let done = model.phase
        await model.reviewPending()
        model.cancel()
        #expect(model.phase == done)
        fails.remove("Caches")
        await model.reviewPending()
        await model.confirm()
        #expect(model.pending.isEmpty && !box.exists("home/Library/Caches/org.example.notes"))
    }

    /// Refused before the question, it is not in what was confirmed.
    @Test func whatWasInUseWhenCheckingCanBeTriedAgain() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        let folder = "home/Library/Caches/org.example.notes"
        let file = box.url(folder + "/aberto").path
        try Data("x".utf8).write(to: URL(fileURLWithPath: file))
        let model = UninstallModel(environment: box.environment)
        await model.scan()
        model.set(try item(model, "Notas"), selected: true)
        let tail = Process()
        tail.executableURL = URL(fileURLWithPath: "/usr/bin/tail")
        tail.arguments = ["-f", file]
        tail.standardOutput = FileHandle.nullDevice
        try tail.run()
        defer { tail.terminate() }
        let limit = Date() + 10
        while try InUseGuard().snapshot().users(of: file, project: file).isEmpty { try #require(Date() < limit) }
        await model.review()
        guard case .confirming(let review) = model.phase else { return #expect(Bool(false)) }
        #expect(review.refused.count == 1)
        await model.confirm()
        #expect(model.pending.map(\.leftovers) == [[box.url(folder).path]])
        tail.terminate()
        tail.waitUntilExit()
        await model.reviewPending()
        await model.confirm()
        #expect(model.pending.isEmpty && !box.exists(folder))
    }

    @Test func whatIsBlockedCannotBeChosen() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        try box.file("Applications/Notas.app/Contents/Library/LaunchDaemons/x.plist")
        let studio = box.url("Applications/Estúdio.app").path
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: studio)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: studio) }
        let model = UninstallModel(environment: box.environment)
        await model.scan()
        for item in model.found?.items ?? [] { model.set(item, selected: true) }
        #expect(model.found?.items.count == 2 && model.selected.isEmpty)
    }

    @Test func theCommandForHomebrewListsOnlyWhatLeft() throws {
        func app(_ name: String, cask: String?) -> AppItem {
            AppItem(
                app: AppEntry(
                    path: "/a/\(name).app", name: name, bundleID: "a.\(name)", cask: cask, ids: [], names: [], groups: []),
                size: 1, identity: FileIdentity(device: 1, inode: 1, changeTime: Date()), seenAt: Date(), leftovers: [], kept: [])
        }
        let review = UninstallReview(items: [app("x", cask: "x-app"), app("y", cask: "y-app"), app("z", cask: nil)], refused: [])
        var results = UninstallResults()
        #expect(UninstallModel.homebrewCommand(review, results) == nil)
        results.rows = [
            UninstallRow(app: "/a/x.app", path: "/a/x.app", size: 1, outcome: .trashed(nil)),
            UninstallRow(app: "/a/y.app", path: "/a/y.app", size: 1, outcome: .failed("não")),
        ]
        #expect(UninstallModel.homebrewCommand(review, results) == "brew uninstall --cask --force x-app")
        var peers = review
        peers.items[0].app.caskPeers = ["/usr"]
        #expect(UninstallModel.homebrewCommand(peers, results) == nil)
        #expect(UninstallModel.kept(review, results).map(\.path) == ["/a/y.app", "/a/z.app"])
    }

    @Test func theAppBlocksOtherScreensAndForgetsWhatLeft() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        let state = AppState(environment: box.environment)
        await state.junk.scan()
        let caches = state.junk.found?.caches.items.count ?? 0
        await state.uninstall.scan()
        state.uninstall.set(try item(state.uninstall, "Notas"), selected: true)
        await state.uninstall.review()
        await state.uninstall.confirm()
        #expect(!state.isActing)
        #expect(state.junk.found?.caches.items.contains { $0.path.hasSuffix("org.example.notes") } != true)
        #expect(caches == 0 || (state.junk.found?.caches.items.count ?? 0) < caches)
    }
}
