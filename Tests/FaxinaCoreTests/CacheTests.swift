import Darwin
import Foundation
import Testing

@testable import FaxinaCore

/// The apps that are open, as far as the tests are concerned.
private final class Running: @unchecked Sendable {
    private let lock = NSLock()
    private var ids: Set<String> = []
    func open(_ id: String) { lock.withLock { _ = ids.insert(id) } }
    func contains(_ id: String) -> Bool { lock.withLock { ids.contains(id) } }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int {
        lock.withLock {
            value += 1
            return value
        }
    }
}

private let caches = "home/Library/Caches/"
private let browser = "org.example.browser"
private let rules = [
    CacheRule(
        id: "browser", name: "Navegador", kind: .browser, path: "Example/Browser",
        bundleIDs: [browser, browser + ".beta"])
]

extension FileSandbox {
    fileprivate func app(_ place: String, id: String) throws {
        try folder(place + "/Contents")
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": id], format: .xml, options: 0)
        try data.write(to: URL(fileURLWithPath: path(place + "/Contents/Info.plist")))
    }

    /// A browser of the rules, an app outside them, an Apple app and an unknown folder.
    fileprivate func fill() throws {
        try app("Applications/Navegador.app", id: browser)
        try app("Applications/Suite/Editor.app", id: "org.example.Editor")
        try app("Applications/Apple.app", id: "com.apple.Something")
        try file(caches + "Example/Browser/Default/Cache/data", kilobytes: 300)
        try file(caches + "org.example.editor/thumbs/data", kilobytes: 200)
        try file(caches + "com.apple.Something/data", kilobytes: 200)
        try file(caches + "org.example.gone/data", kilobytes: 200)
    }

    fileprivate func scanner(protected: [String] = [], rules: [CacheRule] = rules) -> CacheScanner {
        CacheScanner(
            config: config([], protected: protected), home: home,
            applications: [URL(fileURLWithPath: path("Applications"))], minimumSize: 1000, rules: rules, ownID: "org.faxina")
    }

    fileprivate func cleaner(
        protected: [String] = [], running: Running = Running(), rules: [CacheRule] = rules, history: HistoryStore? = nil,
        willRemove: @escaping @Sendable () -> Void = {}
    ) -> CacheCleaner {
        let trash = path("trash")
        return CacheCleaner(
            config: config([], protected: protected), scanner: scanner(protected: protected, rules: rules),
            history: history ?? self.history,
            remover: Remover(trash: { url in
                let destination = URL(fileURLWithPath: trash + "/" + UUID().uuidString)
                try FileManager.default.moveItem(at: url, to: destination)
                return destination
            }), inUse: InUseGuard(), isRunning: { running.contains($0) }, willRemove: willRemove)
    }

    fileprivate func relative(_ items: [CacheItem]) -> [String] { items.map { String($0.path.dropFirst(base.count + 1)) } }
}

@Suite struct CacheScannerTests {
    @Test func theRulesShippedAreValid() throws {
        let rules = try CacheRule.bundled()
        #expect(!rules.isEmpty && rules.allSatisfy(\.isValid))
        #expect(Set(rules.map(\.id)).count == rules.count)
        #expect(Set(rules.map { $0.path.lowercased() }).count == rules.count)
        #expect(!rules.flatMap(\.bundleIDs).contains(where: CacheEntry.isApple))
        for rule in rules {
            for other in rules where other != rule {
                #expect(!SafetyFS.folded(other.components).starts(with: SafetyFS.folded(rule.components)))
            }
        }
    }

    @Test func findsWhatBelongsToAKnownApp() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()

        let found = try box.scanner().scan()

        #expect(box.relative(found.items) == [caches + "Example/Browser", caches + "org.example.editor"])
        #expect(found.items.map(\.action) == [.delete, .trash])
        #expect(found.items.map(\.kind) == [.browser, .app])
        #expect(found.items.map(\.name) == ["Navegador", "Editor"])
        #expect(found.items[1].bundleIDs == ["org.example.Editor"])
        #expect(found.items[0].appPath == box.path("Applications/Navegador.app"))
        #expect(found.skipped.isEmpty)
        // Neither the Apple one, which is never offered nor counted.
        #expect(found.unknown == 1)
    }

    @Test func sizesMatchDu() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        for item in try box.scanner().scan().items {
            let process = Process()
            let pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/du")
            process.arguments = ["-sk", item.path]
            process.standardOutput = pipe
            try process.run()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            #expect(output.split(separator: "\t").first.flatMap { Int64($0) } == item.size / 1024)
        }
    }

    @Test func neitherFaxinaNorAppleNorABrowserTwice() {
        let apps = ["org.faxina", "com.apple.Safari", browser].map { InstalledApp(bundleID: $0, name: $0, path: "/a/" + $0) }
        let entries = CacheEntry.all(
            rules: rules, apps: apps, names: ["org.faxina", "com.apple.Safari", browser, "Example"], excluding: "ORG.faxina")
        // What a browser keeps under its identifier is not covered by its rule.
        #expect(entries.map(\.relative) == [["Example", "Browser"], [browser]])
        #expect(entries.map(\.kind) == [.browser, .app])
        #expect(entries[0].appNames == [browser: browser])
        #expect(entries.map(\.action) == [.delete, .trash])
    }

    @Test(arguments: ["Metadata", "..", ".", "a/b.c", "Example"])
    func anIdentifierThatIsNoneOffersNothing(_ id: String) {
        let app = InstalledApp(bundleID: id, name: "x", path: "/a/x.app")
        #expect(CacheEntry.all(rules: rules, apps: [app], names: ["Metadata", "Example", "b.c"], excluding: nil).count == 1)
    }

    @Test(arguments: ["../Preferences", "a/../../b", "/etc", "", "/", "."])
    func aRuleCannotLeaveTheCaches(_ place: String) throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.file("home/Library/Preferences/x", kilobytes: 100)
        try box.folder(caches)
        let bad = CacheRule(id: "bad", name: "Bad", kind: .app, path: place, bundleIDs: ["x"])
        #expect(!bad.isValid)
        #expect(try box.scanner(rules: [bad]).entries().isEmpty)
    }

    @Test(arguments: [
        "home/Library/Caches/Example/Browser", "home/Library/Caches/Example/Browser/Default/Cache",
        "home/Library/Caches/EXAMPLE",
    ])
    func protectedFoldersAreSkipped(_ place: String) throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        let found = try box.scanner(protected: [place]).scan()
        #expect(box.relative(found.items) == [caches + "org.example.editor"])
        #expect(found.skipped.map(\.reason) == ["pasta protegida"])
    }

    @Test func protectedCachesAreNotEvenListed() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        #expect(throws: CacheScanError.isProtected) { try box.scanner(protected: ["home/Library"]).scan() }
    }

    @Test func linksAreNotFollowed() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        try box.file("elsewhere/data", kilobytes: 300)
        // The folder itself, and one on the way to it.
        try FileManager.default.removeItem(atPath: box.path(caches + "org.example.editor"))
        try FileManager.default.createSymbolicLink(
            atPath: box.path(caches + "org.example.editor"), withDestinationPath: box.path("elsewhere"))
        try FileManager.default.moveItem(atPath: box.path(caches + "Example"), toPath: box.path("Example"))
        try FileManager.default.createSymbolicLink(
            atPath: box.path(caches + "Example"), withDestinationPath: box.path("Example"))

        let found = try box.scanner().scan()

        #expect(found.items.isEmpty)
        #expect(found.skipped.map(\.reason) == ["o caminho passa por um link"])
    }

    @Test func cachesMovedElsewhereByALinkAreLeftAlone() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.folder("home/Library")
        try box.file("elsewhere/Example/Browser/data", kilobytes: 300)
        try FileManager.default.createSymbolicLink(
            atPath: box.path("home/Library/Caches"), withDestinationPath: box.path("elsewhere"))
        #expect(throws: CacheScanError.isLink) { try box.scanner().scan() }
    }

    @Test(arguments: ["Login Data", "Default/History", "Profiles/a.default/places.sqlite", "Default/.git/HEAD",
        "Data/One/Default/a/b/Login Data", "Default/IndexedDB/x", "a/b/c/d/prefs.js",
    ])
    func aFolderWithPersonalDataIsNotACache(_ file: String) throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        try box.file(caches + "Example/Browser/" + file, kilobytes: 4)
        let found = try box.scanner().scan()
        #expect(box.relative(found.items) == [caches + "org.example.editor"])
        #expect(found.skipped.map(\.reason) == ["parece guardar dados pessoais, e não só cache"])
    }

    @Test func aFolderItCannotReadIsNotOffered() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        let closed = box.path(caches + "Example/Browser/Default/Cache/deep/closed")
        try box.folder(caches + "Example/Browser/Default/Cache/deep/closed")
        chmod(closed, 0)
        defer { chmod(closed, 0o755) }
        let found = try box.scanner().scan()
        #expect(found.skipped.map(\.reason) == ["não foi possível ler tudo o que há nela"])
    }

    @Test func noCachesAtAll() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        #expect(try box.scanner().scan() == CacheScanResult(items: [], skipped: [], unknown: 0))
    }
}

@Suite struct CacheCleanerTests {
    @Test func deletesTheKnownOnesAndMovesTheOthers() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        let cleaner = box.cleaner()
        let review = try cleaner.review(try box.scanner().scan().items)
        #expect(review.refused.isEmpty && review.items.count == 2)

        let results = try cleaner.apply(review)

        #expect(results.first?.outcome == .deleted)
        guard case .trashed(let place?) = results.last?.outcome else {
            Issue.record("not in the Trash")
            return
        }
        #expect(FileManager.default.fileExists(atPath: place + "/thumbs/data"))
        #expect(!box.exists(caches + "Example/Browser") && !box.exists(caches + "org.example.editor"))
        // What was not asked for is where it was.
        #expect(box.exists(caches + "Example") && box.exists(caches + "org.example.gone/data"))
        #expect(box.exists(caches + "com.apple.Something/data"))
        let entries = try box.history.entries()
        #expect(entries.map(\.outcome) == [.started, .deleted, .started, .trashed])
        #expect(entries.map(\.ruleID) == ["cache-browser", "cache-browser", "cache-app", "cache-app"])
    }

    @Test(arguments: [browser, browser + ".beta"])
    func anOpenAppKeepsItsCache(_ id: String) throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        let running = Running()
        running.open(id)
        let review = try box.cleaner(running: running).review(try box.scanner().scan().items)
        #expect(box.relative(review.items) == [caches + "org.example.editor"])
        #expect(review.refused.map(\.reason) == ["O app está aberto. Feche-o e tente de novo."])
    }

    /// Between the question and the answer, and at the last instant.
    @Test(arguments: [false, true])
    func anAppOpenedMeanwhileKeepsItsCache(atTheLastInstant: Bool) throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        let running = Running()
        let cleaner = box.cleaner(running: running) { if atTheLastInstant { running.open(browser) } }
        let review = try cleaner.review(try box.scanner().scan().items.filter { $0.kind == .browser })
        #expect(review.items.count == 1)
        if !atTheLastInstant { running.open(browser) }

        #expect(try cleaner.apply(review).map(\.outcome) == [.refused("O app está aberto. Feche-o e tente de novo.")])
        #expect(box.exists(caches + "Example/Browser/Default/Cache/data"))
        #expect(try box.history.entries().last?.outcome == (atTheLastInstant ? .failed : nil))
    }

    @Test func aFileOpenedByAnotherProgramKeepsTheCache() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        let items = try box.scanner().scan().items
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tail")
        process.arguments = ["-f", box.path(caches + "Example/Browser/Default/Cache/data")]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer {
            process.terminate()
            process.waitUntilExit()
        }
        for _ in 0..<100 {
            if try !InUseGuard().snapshot().users(of: items[0].path, project: items[0].path).isEmpty { break }
            usleep(50_000)
        }
        let review = try box.cleaner().review(items)
        #expect(review.refused.count == 1 && review.refused[0].reason.contains("tail"))
    }

    @Test func whatChangedAfterTheScanStays() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        let cleaner = box.cleaner()
        let review = try cleaner.review(try box.scanner().scan().items)
        try box.file(caches + "Example/Browser/Default/Cache/new", kilobytes: 4)
        // Another folder with the same name.
        try FileManager.default.moveItem(
            atPath: box.path(caches + "org.example.editor"), toPath: box.path("moved"))
        try box.file(caches + "org.example.editor/precious", kilobytes: 4)

        for result in try cleaner.apply(review) {
            guard case .refused = result.outcome else {
                Issue.record("\(result.outcome)")
                continue
            }
        }
        #expect(box.exists(caches + "Example/Browser/Default/Cache/data"))
        #expect(box.exists(caches + "org.example.editor/precious"))
    }

    @Test func aLinkPutInItsPlaceIsNotFollowed() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        let cleaner = box.cleaner()
        let review = try cleaner.review(try box.scanner().scan().items)
        for name in ["Example/Browser", "org.example.editor"] {
            try FileManager.default.moveItem(atPath: box.path(caches + name), toPath: box.path(UUID().uuidString))
            try box.file("precious/data", kilobytes: 4)
            try FileManager.default.createSymbolicLink(
                atPath: box.path(caches + name), withDestinationPath: box.path("precious"))
        }
        #expect(try cleaner.apply(review).allSatisfy { if case .refused = $0.outcome { true } else { false } })
        #expect(box.exists("precious/data"))
    }

    @Test func protectedMeanwhile() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        let items = try box.scanner().scan().items
        let review = try box.cleaner(protected: [caches + "Example", caches + "org.example.editor/thumbs"]).review(items)
        #expect(review.items.isEmpty)
        #expect(review.refused.allSatisfy { $0.reason == "Fica como está: pasta protegida." })
    }

    /// Whatever is asked for, only what the scanner proposes is touched, and never more
    /// destructively.
    @Test func nothingOutsideTheProposalIsTouched() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        let items = try box.scanner().scan().items
        var apple = items[0]
        apple.path = box.path(caches + "com.apple.Something")
        var documents = items[0]
        documents.path = box.path("home/Docs")
        var harsher = items[1]
        harsher.action = .delete
        var unheard = items[0]
        unheard.bundleIDs = []

        for item in [apple, documents, harsher, unheard] {
            #expect(try box.cleaner().review([item]).items.isEmpty)
            let forged = CacheReview(items: [item], refused: [])
            guard case .refused = try box.cleaner().apply(forged).first?.outcome else {
                Issue.record("touched \(item.path)")
                return
            }
        }
        #expect(try box.history.entries().isEmpty)
    }

    @Test func withoutHistoryNothingIsRemoved() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        try box.folder("history-folder")
        let cleaner = box.cleaner(history: HistoryStore(fileURL: URL(fileURLWithPath: box.path("history-folder"))))
        let review = try cleaner.review(try box.scanner().scan().items)
        #expect(throws: CacheCleaner.Failure.self) { try cleaner.apply(review) }
        #expect(box.exists(caches + "Example/Browser/Default/Cache/data"))
    }

    @Test func whenTheHistoryStopsWorkingNothingElseIsRemoved() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        let file = box.path("history.jsonl")
        let cleaner = box.cleaner {
            try? FileManager.default.removeItem(atPath: file)
            try? FileManager.default.createDirectory(atPath: file, withIntermediateDirectories: false)
        }
        let review = try cleaner.review(try box.scanner().scan().items)
        #expect {
            try cleaner.apply(review)
        } throws: { error in
            guard case CacheCleaner.Failure.historyUnavailable(_, let done) = error else { return false }
            return done.map(\.outcome) == [.deleted]
        }
        #expect(!box.exists(caches + "Example/Browser") && box.exists(caches + "org.example.editor/thumbs/data"))
    }

    @Test func stopsBetweenTwoCaches() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        let cleaner = box.cleaner { withUnsafeCurrentTask { $0?.cancel() } }
        let review = try cleaner.review(try box.scanner().scan().items)
        let results = try await Task.detached { try cleaner.apply(review) }.value
        #expect(results.map(\.outcome) == [.deleted])
        #expect(box.exists(caches + "org.example.editor/thumbs/data"))
    }

    @Test func aRemovalCutInHalfIsReportedAsSuch() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        try box.file(caches + "Example/Browser/Default/Cache/more", kilobytes: 4)
        let folder = box.path(caches + "Example/Browser/Default/Cache")
        defer { chmod(folder, 0o755) }
        // The first file goes, then the folder no longer lets go of the others.
        let count = Counter()
        let cleaner = CacheCleaner(
            config: box.config([]), scanner: box.scanner(), history: box.history,
            remover: Remover(trash: { _ in nil }, willRemove: { _ in if count.next() == 2 { chmod(folder, 0o555) } }),
            inUse: InUseGuard(), isRunning: { _ in false }, willRemove: {})
        let review = try cleaner.review(try box.scanner().scan().items.filter { $0.action == .delete })
        guard case .partial = try cleaner.apply(review).first?.outcome else {
            Issue.record("not partial")
            return
        }
        #expect(try box.history.entries().last?.outcome == .partial)
    }

    @Test func aClosedAppIsMeasuredAgain() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.fill()
        let item = try #require(try box.scanner().scan().items.first)
        try box.file(caches + "Example/Browser/Default/Cache/last", kilobytes: 100)
        let again = try #require(try box.scanner().refresh(item))
        #expect(again.size == item.size + 100 * 1024 && again.seenAt > item.seenAt)
        #expect(try box.cleaner().review([item]).items.isEmpty)
        #expect(try box.cleaner().review([again]).items == [again])
        try FileManager.default.removeItem(atPath: item.path)
        #expect(try box.scanner().refresh(item) == nil)
    }
}
