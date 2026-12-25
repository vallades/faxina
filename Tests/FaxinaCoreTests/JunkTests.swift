import Darwin
import Foundation
import Testing

@testable import FaxinaCore

private let logs = "home/Library/Logs/"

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

extension FileSandbox {
    @discardableResult
    fileprivate func old(_ relative: String, days: Double = 40, kilobytes: Int = 100) throws -> String {
        let path = try file(relative, kilobytes: kilobytes)
        try age(path, days: days)
        return path
    }

    fileprivate func logScanner(protected: [String] = []) -> LogScanner {
        LogScanner(config: config([], protected: protected), home: home)
    }

    fileprivate func installerScanner(protected: [String] = []) -> InstallerScanner {
        InstallerScanner(
            config: config([], protected: protected), home: home,
            applications: [URL(fileURLWithPath: path("Applications"))], minimumSize: 1000)
    }

    fileprivate func mover(
        _ purpose: FileTrasher.Purpose, protected: [String] = [], inUse: InUseGuard = InUseGuard(),
        willMove: @escaping @Sendable () -> Void = {}
    ) throws -> FileTrasher {
        let trash = path("trash")
        var config = config([], protected: protected)
        if purpose == .installers { config = try InstallerScanner.scope(config, home: home) }
        return FileTrasher(
            config: config, purpose: purpose, history: history,
            trash: { url in
                let destination = URL(fileURLWithPath: trash + "/" + UUID().uuidString)
                try FileManager.default.moveItem(at: url, to: destination)
                return destination
            }, inUse: inUse, home: home, willMove: willMove)
    }

    fileprivate func names(_ result: LogScanner.Result) -> [String] {
        result.groups.flatMap(\.files).map { String($0.path.dropFirst(path(logs).count)) }.sorted()
    }
}

@Suite struct LogScannerTests {
    @Test func findsOnlyOldLogs() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.old(logs + "Editor/main.log", kilobytes: 300)
        try box.old(logs + "Editor/deep/er/main.log.2.gz")
        try box.old(logs + "DiagnosticReports/Editor-2026.ips")
        try box.old(logs + "loose.log")
        try box.old(logs + "Editor/recent.log", days: 20)
        try box.old(logs + "Editor/database.sqlite")
        try box.old(logs + ".hidden/main.log")
        try box.old("home/Library/Other/main.log")

        let result = try box.logScanner().scan()

        #expect(box.names(result) == ["DiagnosticReports/Editor-2026.ips", "Editor/deep/er/main.log.2.gz", "Editor/main.log", "loose.log"])
        #expect(result.groups.map(\.name).first == "Editor")
        #expect(Set(result.groups.map(\.name)) == ["Editor", "DiagnosticReports", nil])
        #expect(result.skipped.isEmpty)
    }

    @Test(arguments: [
        ("a.log", true), ("a.LOG", true), ("a.log.1", true), ("a.log.old", true), ("a.log.0.gz", true),
        ("a.b.crash", true), ("a.2026.ips", true), ("log", false), (".log", false), ("a.txt", false), ("a.gz", false),
        ("a.log.zip", false), ("catalog", false), ("a.1", false), ("a.", false), ("a.log.", false), ("a.log.db", false),
        ("000003.log", false), ("000003.log.1", false), ("app.000003.log", true),
    ])
    func knowsTheNameOfALog(_ name: String, _ expected: Bool) {
        #expect(LogScanner.isLog(name) == expected)
    }

    @Test func neverFollowsALink() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.old("home/Docs/diary.log")
        try box.folder("home/Library/Logs")
        symlink(box.path("home/Docs"), box.path(logs + "Editor"))
        symlink(box.path("home/Docs/diary.log"), box.path(logs + "diary.log"))
        #expect(try box.logScanner().scan().groups.isEmpty)

        try FileManager.default.removeItem(atPath: box.path("home/Library/Logs"))
        symlink(box.path("home/Docs"), box.path("home/Library/Logs"))
        let result = try box.logScanner().scan()
        #expect(result.groups.isEmpty && result.skipped.count == 1)
    }

    @Test func protectedFoldersAreLeftOut() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.old(logs + "Editor/main.log")
        try box.old(logs + "Other/main.log")
        #expect(box.names(try box.logScanner(protected: [logs + "editor"]).scan()) == ["Other/main.log"])
        #expect(try box.logScanner(protected: ["home/Library"]).scan().groups.isEmpty)
    }

    @Test func noLogsFolderIsNotAProblem() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        #expect(try box.logScanner().scan() == LogScanner.Result())
    }

    @Test func aFolderItCannotReadIsSaid() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.old(logs + "Closed/main.log")
        try box.old(logs + "Editor/main.log")
        chmod(box.path(logs + "Closed"), 0)
        defer { chmod(box.path(logs + "Closed"), 0o755) }
        let result = try box.logScanner().scan()
        #expect(box.names(result) == ["Editor/main.log"] && result.skipped.count == 1)
    }
}

@Suite struct InstallerScannerTests {
    @Test func findsOldInstallersOnlyInDownloads() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.old("home/Downloads/Editor-1.2.dmg", kilobytes: 300)
        try box.old("home/Downloads/sub/Tool.pkg", kilobytes: 200)
        try box.old("home/Downloads/New.dmg", days: 3)
        try box.old("home/Downloads/photos.zip")
        try box.old("home/Docs/Other.dmg")
        try box.folder("Applications/Editor.app/Contents")
        let plist = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": "org.example.editor"], format: .xml, options: 0)
        try plist.write(to: URL(fileURLWithPath: box.path("Applications/Editor.app/Contents/Info.plist")))

        let result = try box.installerScanner().scan()

        #expect(result.installers.map { ($0.file.path as NSString).lastPathComponent } == ["Editor-1.2.dmg", "Tool.pkg"])
        #expect(result.installers.map(\.installedApp) == ["Editor", nil])
    }

    /// Copying or unpacking keeps the old date of the file.
    @Test func whatJustArrivedIsNotOld() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        let path = try box.file("home/Downloads/Tool.pkg", kilobytes: 200)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -400 * 24 * 3600)], ofItemAtPath: path)
        #expect(try box.installerScanner().scan().installers.isEmpty)
        try age(path, days: 40)
        #expect(try box.installerScanner().scan().installers.count == 1)
    }

    @Test(arguments: [
        ("Firefox 120.0.dmg", "Firefox"), ("firefox-120.0-mac-arm64.dmg", "Firefox"), ("googlechrome.dmg", "Google Chrome"),
        ("Google-Chrome_latest.dmg", "Google Chrome"), ("Câmera 2.pkg", "Camera"), ("Firefox Nightly.dmg", nil),
        ("Fire.dmg", nil), ("Relatório.dmg", nil), ("Go 1.dmg", nil), (".dmg", nil),
    ] as [(String, String?)])
    func comparesTheNames(_ file: String, _ app: String?) {
        #expect(InstallerScanner.app(of: file, in: ["Firefox", "Google Chrome", "Camera", "Go", "Chrome"]) == app)
    }

    @Test func aProtectedOrMisleadingDownloadsIsLeftAlone() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        #expect(try box.installerScanner().scan() == InstallerScanner.Result())
        try box.old("home/Downloads/Editor.dmg")
        let result = try box.installerScanner(protected: ["home/Downloads"]).scan()
        #expect(result.installers.isEmpty && result.skipped.count == 1)
        try FileManager.default.removeItem(atPath: box.path("home/Downloads"))
        symlink(box.path("home"), box.path("home/Downloads"))
        try box.old("home/Editor.dmg")
        let link = try box.installerScanner().scan()
        #expect(link.installers.isEmpty && link.skipped.count == 1)
    }
}

@Suite struct JunkMovingTests {
    @Test func logsGoToTheTrashAndIntoTheHistory() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.old(logs + "Editor/a.log")
        try box.old(logs + "Editor/b.log")
        let files = try box.logScanner().scan().groups.flatMap(\.files)
        let mover = try box.mover(.logs)
        let review = try mover.review(files)
        #expect(review.items.count == 2 && box.exists(logs + "Editor/a.log"))

        let results = try mover.apply(review)

        #expect(results.count == 2)
        #expect(results.allSatisfy { if case .trashed = $0.outcome { true } else { false } })
        #expect(!box.exists(logs + "Editor/a.log") && box.exists(logs + "Editor"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: box.path("trash")).count == 2)
        #expect(try box.history.entries().allSatisfy { $0.ruleID == "log" && $0.action == .trash })
    }

    /// The one for logs acts only on logs, whatever it is handed.
    @Test func refusesWhatIsNotAnOldLog() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.old("home/Docs/diary.log")
        try box.old(logs + "Editor/main.log")
        let personal = try await box.scan().files
        let log = try #require(try box.logScanner().scan().groups.first?.files.first)
        #expect(try box.mover(.logs).review(personal).items.isEmpty)
        #expect(try box.mover(.logs, protected: [logs + "Editor"]).review([log]).items.isEmpty)
        // And the others do not act on logs.
        #expect(try box.mover(.personal).review([log]).items.isEmpty)
        #expect(try box.trasher(["home"]).review([log]).items.isEmpty)
        #expect(try box.mover(.logs).review([log]).items.count == 1)

        // Written to since: recent, and no longer what was seen.
        try box.file(logs + "Editor/main.log")
        #expect(try box.mover(.logs).review([log]).items.isEmpty)
        var forged = log
        var info = stat()
        #expect(lstat(log.path, &info) == 0)
        forged.modified = FileScanner.date(info.st_mtimespec)
        forged.length = info.st_size
        #expect(try box.mover(.logs).review([forged]).refused.first?.reason.contains("recente") == true)
    }

    @Test func anythingElseInTheLogsFolderIsRefused() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.old(logs + "Editor/main.log")
        let log = try #require(try box.logScanner().scan().groups.first?.files.first)
        for name in ["Editor/data.sqlite", "Editor/000003.log", ".hidden/main.log", "Repo/main.log"] {
            var forged = log
            forged.path = try box.old(logs + name)
            if name.hasPrefix("Repo") { try box.folder(logs + "Repo/.git") }
            var info = stat()
            #expect(lstat(forged.path, &info) == 0)
            forged.inode = UInt64(info.st_ino)
            forged.modified = FileScanner.date(info.st_mtimespec)
            #expect(forged.matches(info))
            #expect(try box.mover(.logs).review([forged]).refused.count == 1, "\(name)")
        }
    }

    /// Only for logs may one answer about open files serve more than one file.
    @Test(arguments: [(FileTrasher.Purpose.logs, 1), (.installers, 3), (.personal, 3)])
    func asksWhatIsOpenForEachFile(_ purpose: FileTrasher.Purpose, _ expected: Int) async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        // Counts the calls and answers as the real one.
        let count = box.path("count")
        let script = box.path("lsof.sh")
        try "#!/bin/sh\necho x >> '\(count)'\nexec /usr/sbin/lsof \"$@\"\n".write(
            toFile: script, atomically: true, encoding: .utf8)
        chmod(script, 0o755)
        let place = [.logs: logs, .installers: "home/Downloads/", .personal: "home/Docs/"][purpose] ?? ""
        for name in ["a", "b", "c"] { try box.old(place + name + (purpose == .logs ? ".log" : ".dmg")) }
        let files =
            purpose == .logs
            ? try box.logScanner().scan().groups.flatMap(\.files) : try await box.scan([String(place.dropLast())]).files
        let guardian = InUseGuard(executableURL: URL(fileURLWithPath: script))
        let mover =
            purpose == .personal
            ? FileTrasher(
                config: box.config(), history: box.history, trash: { _ in nil }, inUse: guardian, home: box.home)
            : try box.mover(purpose, inUse: guardian)
        let review = try mover.review(files)
        #expect(review.items.count == 3)
        try FileManager.default.removeItem(atPath: count)

        let clock = ContinuousClock.now
        _ = try mover.apply(review)

        let calls = try String(contentsOfFile: count, encoding: .utf8).split(separator: "\n").count
        // On a slow machine one answer may expire before the last log.
        if purpose == .logs, ContinuousClock.now - clock > .seconds(2) { return }
        #expect(calls == expected)
    }

    @Test func aLogOpenInAProgramStays() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        let path = try box.old(logs + "Editor/main.log")
        let files = try box.logScanner().scan().groups.flatMap(\.files)
        let reader = Process()
        reader.executableURL = URL(fileURLWithPath: "/usr/bin/tail")
        reader.arguments = ["-f", path]
        reader.standardOutput = FileHandle.nullDevice
        reader.standardError = FileHandle.nullDevice
        try reader.run()
        defer {
            reader.terminate()
            reader.waitUntilExit()
        }
        let limit = Date(timeIntervalSinceNow: 20)
        while try box.mover(.logs).review(files).refused.isEmpty, Date() < limit { usleep(100_000) }
        #expect(try box.mover(.logs).review(files).refused.first?.reason.contains("tail") == true)
    }

    @Test func aLogSwappedAtTheLastMomentStays() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.old(logs + "Editor/main.log")
        let path = box.path(logs + "Editor/main.log")
        let target = try box.old("home/Docs/diary.log")
        let mover = try box.mover(.logs) {
            unlink(path)
            symlink(target, path)
        }
        let review = try mover.review(try box.logScanner().scan().groups.flatMap(\.files))
        guard case .refused = try mover.apply(review).first?.outcome else {
            Issue.record("moved")
            return
        }
        #expect(box.exists("home/Docs/diary.log"))
    }

    @Test func onlyInstallersInDownloadsMoveAsInstallers() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.old("home/Downloads/Editor.dmg")
        try box.old("home/Downloads/photos.zip")
        try box.old("home/Docs/Other.dmg")
        let all = try await box.scan(["home/Downloads", "home/Docs"]).files
        let mover = try box.mover(.installers)
        let review = try mover.review(all)
        #expect(review.items.map { ($0.path as NSString).lastPathComponent } == ["Editor.dmg"])
        #expect(review.refused.count == 2)
        _ = try mover.apply(review)
        #expect(!box.exists("home/Downloads/Editor.dmg") && box.exists("home/Downloads/photos.zip"))
        #expect(try box.history.entries().last?.ruleID == "instalador")
    }
}

@Suite struct JunkCleanerTests {
    private func cleaner(_ box: FileSandbox, trash: Remover.Trash? = nil) throws -> JunkCleaner {
        let folder = box.path("trash")
        return try JunkCleaner(
            config: box.config([]), home: box.home, applications: [URL(fileURLWithPath: box.path("Applications"))],
            history: box.history,
            trash: trash ?? { url in
                let destination = URL(fileURLWithPath: folder + "/" + UUID().uuidString)
                try FileManager.default.moveItem(at: url, to: destination)
                return destination
            }, isRunning: { _ in false })
    }

    private func fill(_ box: FileSandbox) throws -> JunkScanResult {
        try box.file("home/Library/Caches/Firefox/Profiles/a/cache2/data", kilobytes: 1500)
        try box.old(logs + "Editor/a.log")
        try box.old(logs + "Editor/b.log")
        try box.old("home/Downloads/Editor.dmg", kilobytes: 1500)
        return try JunkScanner(
            config: box.config([]), home: box.home, applications: [URL(fileURLWithPath: box.path("Applications"))]
        ).scan()
    }

    private func review(_ cleaner: JunkCleaner, _ found: JunkScanResult) throws -> JunkReview {
        try cleaner.review(
            caches: found.caches.items, logs: found.logs.flatMap(\.files), installers: found.installers.map(\.file))
    }

    @Test func cleansTheThree() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        let found = try fill(box)
        let cleaner = try cleaner(box)
        let review = try review(cleaner, found)
        #expect(review.count == 4 && review.refused.isEmpty)

        let results = cleaner.apply(review)

        #expect(results.failure == nil && results.count == 4)
        #expect(results.caches.map(\.outcome) == [.deleted])
        // Only the cache is gone for good.
        #expect(try FileManager.default.contentsOfDirectory(atPath: box.path("trash")).count == 3)
    }

    @Test func aBrokenHistoryStopsEverythingAfterIt() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        let found = try fill(box)
        let file = box.path("history.jsonl")
        let folder = box.path("trash")
        // Breaks while the first log is being moved.
        let cleaner = try cleaner(box) { url in
            try FileManager.default.removeItem(atPath: file)
            try FileManager.default.createDirectory(atPath: file, withIntermediateDirectories: false)
            let destination = URL(fileURLWithPath: folder + "/" + UUID().uuidString)
            try FileManager.default.moveItem(at: url, to: destination)
            return destination
        }
        let results = cleaner.apply(try review(cleaner, found))
        #expect(results.failure?.contains("histórico") == true)
        #expect(results.caches.count == 1 && results.logs.count == 1 && results.installers.isEmpty)
        #expect(box.exists("home/Downloads/Editor.dmg"))
    }

    @Test func aProblemWithTheCachesDoesNotHoldTheRest() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        _ = try fill(box)
        let caches = box.path("home/Library/Caches")
        try FileManager.default.moveItem(atPath: caches, toPath: box.path("elsewhere"))
        symlink(box.path("elsewhere"), caches)

        let found = try JunkScanner(config: box.config([]), home: box.home, applications: []).scan()

        #expect(found.cacheError == .isLink && found.caches.items.isEmpty)
        #expect(found.logs.count == 1 && found.installers.count == 1)
        let cleaner = try cleaner(box)
        let results = cleaner.apply(try review(cleaner, found))
        #expect(results.failure == nil && results.count == 3)
        #expect(box.exists("elsewhere/Firefox/Profiles/a/cache2/data"))
    }

    @Test func aFailureOfTheCachesStopsBeforeTheLogs() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        let found = try fill(box)
        let cleaner = try cleaner(box)
        let review = try review(cleaner, found)
        let caches = box.path("home/Library/Caches")
        try FileManager.default.moveItem(atPath: caches, toPath: box.path("elsewhere"))
        symlink(box.path("elsewhere"), caches)
        let results = cleaner.apply(review)
        #expect(results.failure != nil && results.count == 0)
        #expect(box.exists(logs + "Editor/a.log") && box.exists("elsewhere/Firefox/Profiles/a/cache2/data"))
    }

    @Test func stoppingLeavesTheRest() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        let found = try fill(box)
        let folder = box.path("trash")
        let cleaner = try cleaner(box) { url in
            withUnsafeCurrentTask { $0?.cancel() }
            let destination = URL(fileURLWithPath: folder + "/" + UUID().uuidString)
            try FileManager.default.moveItem(at: url, to: destination)
            return destination
        }
        let review = try review(cleaner, found)
        let results = await Task.detached { cleaner.apply(review) }.value
        #expect(results.failure == nil && results.logs.count == 1 && results.installers.isEmpty)
        #expect(box.exists("home/Downloads/Editor.dmg"))
    }
}
