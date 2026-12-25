@testable import FaxinaCore
import Foundation
import Testing

@testable import FaxinaUI

/// Makes a file look as if it was put there, and last changed, `days` ago.
private func age(_ path: String, days: Double) throws {
    let date = Date(timeIntervalSinceNow: -days * 24 * 3600)
    try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: path)
    var list = attrlist()
    list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
    list.commonattr = attrgroup_t(ATTR_CMN_ADDEDTIME)
    var time = timespec(tv_sec: Int(date.timeIntervalSince1970), tv_nsec: 0)
    #expect(setattrlist(path, &list, &time, MemoryLayout<timespec>.size, 0) == 0)
}

/// The apps that are open, as far as the tests are concerned.
private final class Apps: @unchecked Sendable {
    private let lock = NSLock()
    private var ids: Set<String> = []
    private var stubborn = false
    var asked: [String] = []

    init(_ ids: Set<String> = [], stubborn: Bool = false) {
        self.ids = ids
        self.stubborn = stubborn
    }
    func isOpen(_ id: String) -> Bool { lock.withLock { ids.contains(id) } }
    func open(_ id: String) { lock.withLock { _ = ids.insert(id) } }
    func quit(_ id: String) {
        lock.withLock {
            asked.append(id)
            if !stubborn { ids.remove(id) }
        }
    }
}

private let firefox = "org.mozilla.firefox"
private let editor = "org.example.editor"

extension Sandbox {
    fileprivate func fill() throws {
        let big = String(repeating: "x", count: 1_500_000)
        try file("home/Library/Caches/Firefox/Profiles/a/cache2/data", big)
        try file("home/Library/Caches/org.example.editor/data", big + big)
        let plist = "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>CFBundleIdentifier</key><string>\(editor)</string></dict></plist>"
        try file("home/Applications/Editor.app/Contents/Info.plist", plist)
    }

    @MainActor fileprivate func junk(_ apps: Apps = Apps()) -> JunkModel {
        var environment = environment
        environment.isRunning = { apps.isOpen($0) }
        environment.quit = { apps.quit($0) }
        let model = JunkModel(environment: environment)
        model.patience = .milliseconds(300)
        model.settling = .zero
        return model
    }
}

@MainActor @Suite struct JunkModelTests {
    @Test func onlyWhatComesBackByItselfIsChosen() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        let model = box.junk()

        await model.scan()

        #expect(model.errorMessage == nil)
        #expect(model.found?.caches.items.map(\.name) == ["Editor", "Firefox"])
        #expect(model.selectedItems.map(\.name) == ["Firefox"])
        await model.confirm()
        #expect(model.phase == .results && box.exists("home/Library/Caches/Firefox"))
    }

    @Test func cleansOnlyWhatWasConfirmed() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        let model = box.junk()
        var cleaned = 0
        model.onCleaned = { cleaned += $0.count }
        await model.scan()

        await model.review()
        guard case .confirming(let review) = model.phase else {
            Issue.record("\(model.phase) \(model.errorMessage ?? "")")
            return
        }
        #expect(review.caches.items.map(\.name) == ["Firefox"])
        #expect(box.exists("home/Library/Caches/Firefox"))
        await model.confirm()

        guard case .done(_, let results, stoppedEarly: false) = model.phase else {
            Issue.record("\(model.phase)")
            return
        }
        #expect(results.rows.map(\.outcome) == [.deleted] && cleaned == 1)
        #expect(!box.exists("home/Library/Caches/Firefox") && box.exists("home/Library/Caches/org.example.editor/data"))
    }

    @Test func anOpenAppCannotBeChosen() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        let model = box.junk(Apps([firefox]))
        await model.scan()

        model.set(try #require(model.found?.caches.items), selected: true)

        #expect(model.open.count == 1)
        #expect(model.selectedItems.map(\.name) == ["Editor"])
    }

    @Test func closingTheAppFreesItsCache() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        let apps = Apps([firefox])
        let model = box.junk(apps)
        await model.scan()
        // What the app writes on the way out must not count as a surprise.
        try box.file("home/Library/Caches/Firefox/Profiles/a/cache2/last", String(repeating: "y", count: 500_000))
        let item = try #require(model.found?.caches.items.first { $0.name == "Firefox" })

        await model.quit(item)

        #expect(apps.asked == [firefox])
        #expect(model.open.isEmpty && model.waiting.isEmpty && model.errorMessage == nil)
        #expect(model.selectedItems.map(\.name) == ["Firefox"])
        #expect(try #require(model.selectedItems.first).size > item.size)
        await model.review()
        guard case .confirming(let review) = model.phase else {
            Issue.record("\(model.phase)")
            return
        }
        #expect(review.caches.items.count == 1 && review.refused.isEmpty)
    }

    @Test func anAppThatDoesNotCloseIsLeftAlone() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        let model = box.junk(Apps([firefox], stubborn: true))
        await model.scan()
        await model.quit(try #require(model.found?.caches.items.first { $0.name == "Firefox" }))
        #expect(model.errorMessage?.contains("continua aberto") == true)
        #expect(model.open.count == 1 && model.waiting.isEmpty && model.selectedItems.isEmpty)
    }

    @Test func noticesAppsOpenedAndClosedOutside() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        let apps = Apps()
        let model = box.junk(apps)
        await model.scan()
        apps.open(firefox)
        await model.refreshOpen()
        #expect(model.selectedItems.isEmpty && model.open.count == 1)
        try box.file("home/Library/Caches/Firefox/Profiles/a/cache2/last", String(repeating: "y", count: 500_000))
        apps.quit(firefox)
        await model.refreshOpen()
        #expect(model.selectedItems.map(\.name) == ["Firefox"])
        await model.review()
        guard case .confirming(let review) = model.phase else {
            Issue.record("\(model.phase)")
            return
        }
        #expect(review.refused.isEmpty)
    }

    /// The list left the screen while the closed app was being measured.
    @Test func whatWasNotMeasuredAgainCannotBeChosen() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        let model = box.junk(Apps([firefox]))
        await model.scan()
        model.set(try #require(model.found?.caches.items), selected: true)
        try box.file("home/Library/Caches/Firefox/Profiles/a/cache2/last", String(repeating: "y", count: 500_000))
        let item = try #require(model.found?.caches.items.first { $0.name == "Firefox" })
        model.settling = .milliseconds(400)
        let quitting = Task { await model.quit(item) }
        try await eventually { model.open.isEmpty }
        await model.review()
        await quitting.value
        model.cancel()
        #expect(model.phase == .results && model.waiting.isEmpty)
        #expect(model.selectedItems.map(\.name) == ["Editor"])

        await model.refreshOpen()

        #expect(model.selectedItems.map(\.name) == ["Editor", "Firefox"])
        await model.review()
        guard case .confirming(let review) = model.phase else {
            Issue.record("\(model.phase)")
            return
        }
        #expect(review.caches.items.count == 2 && review.refused.isEmpty)
    }

    @Test func saysWhichAppsWouldClose() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        let plist = "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>CFBundleIdentifier</key><string>org.mozilla.nightly</string></dict></plist>"
        try box.file("home/Applications/Firefox Nightly.app/Contents/Info.plist", plist)
        let model = box.junk(Apps(["org.mozilla.nightly"]))
        await model.scan()
        let item = try #require(model.found?.caches.items.first { $0.name == "Firefox" })
        #expect(JunkText.open(item, model.openApps(item)) == "Aberto agora: Firefox Nightly")
    }

    @Test func protectedWhileTheQuestionWasOnScreen() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        let model = box.junk()
        await model.scan()
        await model.review()
        box.protected.paths = [box.url("home/Library/Caches/Firefox").path]
        await model.confirm()
        #expect(model.phase == .results && model.errorMessage?.contains("configuração mudou") == true)
        #expect(box.exists("home/Library/Caches/Firefox/Profiles/a/cache2/data"))
    }

    @Test func onlyOneScreenRemovesAtATime() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        let model = box.junk()
        await model.scan()
        await model.review()
        model.isBlocked = { true }
        await model.confirm()
        #expect(model.phase == .results && model.errorMessage == FileMoveModel.blockedMessage)
        #expect(box.exists("home/Library/Caches/Firefox"))
    }

    @Test func aCleanupMakesTheDiskMapOldAndNewSettingsForgetTheList() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        let state = AppState(environment: box.environment)
        await state.junk.scan()
        #expect(state.junk.found != nil)
        state.settings.onChange?()
        #expect(state.junk.found == nil && state.junk.phase == .idle)
        await state.junk.scan()
        await state.junk.review()
        await state.junk.confirm()
        #expect(state.disk.isOutdated)
    }

    private func fillFiles(_ box: Sandbox) throws {
        let big = String(repeating: "x", count: 1_500_000)
        for path in ["home/Library/Logs/Editor/a.log", "home/Library/Logs/Editor/b.log", "home/Downloads/Editor 2.dmg"] {
            try box.file(path, big)
            try age(box.url(path).path, days: 40)
        }
    }

    @Test func logsAndInstallersNeverComeChosen() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        try fillFiles(box)
        let model = box.junk()

        await model.scan()

        #expect(model.found?.logs.map(\.files.count) == [2])
        #expect(model.found?.installers.map(\.installedApp) == ["Editor"])
        #expect(model.selectedLogs.isEmpty && model.selectedInstallers.isEmpty && model.selectedCount == 1)
    }

    @Test func movesTheChosenLogsAndTellsWhatLeft() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.fill()
        try fillFiles(box)
        let model = box.junk()
        var gone: Set<String> = []
        model.onCleaned = { gone = $0 }
        await model.scan()
        let found = try #require(model.found)
        model.set(found.caches.items, selected: false)
        model.set(try #require(found.logs.first?.id), selected: true)
        #expect(model.selectedCount == 2)

        await model.review()
        #expect(box.exists("home/Library/Logs/Editor/a.log"))
        await model.confirm()

        guard case .done(_, let results, stoppedEarly: false) = model.phase else {
            Issue.record("\(model.phase)")
            return
        }
        #expect(results.logs.count == 2 && gone.count == 2)
        #expect(!box.exists("home/Library/Logs/Editor/a.log"))
        #expect(box.exists("home/Downloads/Editor 2.dmg") && box.exists("home/Library/Caches/Firefox"))
    }

    @Test func anInstallerMovedHereLeavesTheOtherScreens() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try fillFiles(box)
        let state = AppState(environment: box.environment)
        await state.downloads.scan()
        #expect(state.downloads.result?.files.count == 1)
        await state.junk.scan()
        state.junk.set(try #require(state.junk.found?.installers.first?.id), selected: true)
        await state.junk.review()
        await state.junk.confirm()
        #expect(state.junk.errorMessage == nil && state.downloads.result?.files.isEmpty == true)
    }

    @Test func anInstallerMovedOnAnotherScreenLeavesThisOne() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try fillFiles(box)
        let state = AppState(environment: box.environment)
        await state.junk.scan()
        state.junk.set(try #require(state.junk.found?.installers.first?.id), selected: true)
        await state.downloads.scan()
        state.downloads.set(try #require(state.downloads.result?.files.first), selected: true)
        await state.downloads.review()
        await state.downloads.confirm()
        #expect(!box.exists("home/Downloads/Editor 2.dmg"))
        #expect(state.junk.found?.installers.isEmpty == true && state.junk.selectedCount == 0)
    }

    /// Two copies: what is asked here must know when the other one is gone, even when it
    /// went while the question was on screen.
    @Test func warnsAboutTheLastCopyAndAsksAgainWhenItBecomesTheLast() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try fillFiles(box)
        let path = box.url("home/Downloads/Editor 2.dmg").path
        let copy = box.url("home/Docs/copy.dmg").path
        try FileManager.default.createDirectory(at: box.url("home/Docs"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: path, toPath: copy)
        var files: [FoundFile] = []
        for folder in ["home/Downloads", "home/Docs"] {
            let config = Config(roots: [], protectedPaths: [], idleDays: 0, rules: [], fileRoots: [box.url(folder).path])
            files += try await FileScanner(config: config, minimumSize: 1000, home: box.url("home")).scan().files
        }
        #expect(files.count == 2)
        let model = box.junk()
        model.known.found([DuplicateGroup(files)])
        await model.scan()
        model.set(try #require(model.found?.installers.first?.id), selected: true)
        await model.review()
        #expect(model.lastCopies.isEmpty)
        try FileManager.default.removeItem(atPath: copy)

        await model.confirm()

        #expect(model.phase == .results && model.errorMessage == KnownCopies.changedMessage)
        #expect(FileManager.default.fileExists(atPath: path))
        await model.review()
        #expect(model.lastCopies == [path])
        await model.confirm()
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    /// The same on the screens of personal files.
    @Test func theOtherScreensAlsoAskAgain() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try fillFiles(box)
        let path = box.url("home/Downloads/Editor 2.dmg").path
        let copy = box.url("home/Docs/copy.dmg").path
        try FileManager.default.createDirectory(at: box.url("home/Docs"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: path, toPath: copy)
        let state = AppState(environment: box.environment)
        await state.downloads.scan()
        let file = try #require(state.downloads.result?.files.first)
        let config = Config(roots: [], protectedPaths: [], idleDays: 0, rules: [], fileRoots: [box.url("home/Docs").path])
        let other = try await FileScanner(config: config, minimumSize: 1000, home: box.url("home")).scan().files
        state.downloads.known.found([DuplicateGroup([file] + other)])
        state.downloads.set(file, selected: true)
        await state.downloads.review()
        try FileManager.default.removeItem(atPath: copy)
        await state.downloads.confirm()
        #expect(state.downloads.errorMessage == KnownCopies.changedMessage)
        #expect(FileManager.default.fileExists(atPath: path))
    }

    @Test func listsTheLogsThatWereNotReached() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try fillFiles(box)
        let model = box.junk()
        await model.scan()
        model.set(try #require(model.found?.logs.first?.id), selected: true)
        await model.review()
        guard case .confirming(let review) = model.phase else {
            Issue.record("\(model.phase)")
            return
        }
        #expect(review.logs.items.count == 2)
        let results = JunkResults(logs: [FileResult(file: review.logs.items[0], outcome: .trashed(nil))])
        #expect(JunkModel.kept(review, results).map(\.path) == [review.logs.items[1].path])
    }

    @Test func aLinkInPlaceOfTheCachesIsSaidAndTheRestIsListed() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try FileManager.default.createDirectory(at: box.url("home/Library"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: box.url("home/Library/Caches"), withDestinationURL: box.url("home/Docs"))
        let model = box.junk()
        await model.scan()
        #expect(model.phase == .idle && model.errorMessage?.contains("link") == true)
        try fillFiles(box)
        await model.scan()
        #expect(model.phase == .results && model.errorMessage?.contains("link") == true)
        #expect(model.found?.logs.count == 1)
    }
}
