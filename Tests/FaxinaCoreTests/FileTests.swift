import Darwin
import Foundation
import Testing

@testable import FaxinaCore

/// A fake home folder with a fake Trash beside it. The real ones are never read
/// nor touched.
private struct FileSandbox {
    let base: String
    let history: HistoryStore

    init() throws {
        let url = TestDirectory.base.appendingPathComponent("faxina-files-\(UUID().uuidString).noindex", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        base = try #require(SafetyFS.realPath(url.path))
        history = HistoryStore(fileURL: URL(fileURLWithPath: base + "/history.jsonl"))
        for folder in ["home/Docs", "trash"] { try self.folder(folder) }
    }

    func remove() { try? FileManager.default.removeItem(atPath: base) }
    func path(_ relative: String) -> String { base + "/" + relative }
    func exists(_ relative: String) -> Bool { FileManager.default.fileExists(atPath: path(relative)) }
    var home: URL { URL(fileURLWithPath: path("home"), isDirectory: true) }

    func folder(_ relative: String) throws {
        try FileManager.default.createDirectory(atPath: path(relative), withIntermediateDirectories: true)
    }

    @discardableResult
    func file(_ relative: String, kilobytes: Int = 100, byte: UInt8 = 7) throws -> String {
        try folder((relative as NSString).deletingLastPathComponent)
        try Data(repeating: byte, count: kilobytes * 1024).write(to: URL(fileURLWithPath: path(relative)))
        return path(relative)
    }

    func config(_ roots: [String] = ["home/Docs"], protected: [String] = []) -> Config {
        Config(
            roots: [], protectedPaths: protected.map(path), idleDays: 30, rules: [], fileRoots: roots.map(path))
    }

    func scan(_ roots: [String] = ["home/Docs"], protected: [String] = []) async throws -> FileScanResult {
        try await FileScanner(
            config: config(roots, protected: protected), minimumSize: 50_000, home: home
        ).scan()
    }

    /// Paths found, relative to the sandbox.
    func found(_ roots: [String] = ["home/Docs"], protected: [String] = []) async throws -> [String] {
        try await scan(roots, protected: protected).files.map { String($0.path.dropFirst(base.count + 1)) }.sorted()
    }

    func trasher(
        _ roots: [String] = ["home/Docs"], protected: [String] = [], beforeMoving: @escaping @Sendable (URL) throws -> Void = { _ in }
    ) -> FileTrasher {
        let trash = path("trash")
        return FileTrasher(
            config: config(roots, protected: protected), history: history,
            trash: { url in
                try beforeMoving(url)
                let destination = URL(fileURLWithPath: trash + "/" + UUID().uuidString)
                try FileManager.default.moveItem(at: url, to: destination)
                return destination
            }, home: home)
    }
}

@Suite struct FileScannerTests {
    @Test func findsLargeFilesLargestFirstWithTheSizeOnDisk() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.file("home/Docs/a.mov", kilobytes: 100)
        let largest = try box.file("home/Docs/deep/down/b.zip", kilobytes: 300)
        try box.file("home/Docs/small.txt", kilobytes: 1)

        let result = try await box.scan()

        #expect(result.files.map(\.path) == [largest, box.path("home/Docs/a.mov")])
        #expect(result.files.map(\.kind) == [.archive, .video])
        #expect(result.filesRead == 3)
        var info = stat()
        #expect(lstat(largest, &info) == 0)
        #expect(result.files[0].size == Int64(info.st_blocks) * 512)
        #expect(result.files[0].length == 300 * 1024)
    }

    @Test func leavesOutWhatIsNotAPersonalFile() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.file("home/Docs/keep.mov")
        for path in [
            "home/Library/x.mov", "home/.hidden/x.mov", "home/Docs/.x.mov", "home/Docs/Photos.photoslibrary/x.mov",
            "home/Docs/Tool.app/Contents/x.mov", "home/Docs/web/node_modules/x.mov", "home/Docs/env/x.mov",
            "home/Docs/repo/x.mov", "home/Docs/bare.git/objects/pack/x.mov", "home/Docs/conda/lib/x.mov",
            "home/Docs/Book.scriv/x.mov", "home/Docs/flagged/x.mov", "home/Docs/flagged.mov",
        ] { try box.file(path) }
        try box.file("home/Docs/bare.git/HEAD", kilobytes: 1)
        try box.folder("home/Docs/bare.git/refs")
        try box.folder("home/Docs/conda/conda-meta")
        #expect(chflags(box.path("home/Docs/flagged"), UInt32(UF_HIDDEN)) == 0)
        #expect(chflags(box.path("home/Docs/flagged.mov"), UInt32(UF_HIDDEN)) == 0)
        // Dotfiles kept in Git must not hide the whole home folder.
        try box.folder("home/.git")
        try box.folder("home/Docs/repo/.git")
        try box.file("home/Docs/env/pyvenv.cfg", kilobytes: 1)

        #expect(try await box.found(["home"]) == ["home/Docs/keep.mov"])
    }

    @Test func aProtectedFolderIsNotReadEvenInAnotherCase() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.file("home/Docs/keep/x.mov")
        try box.file("home/Docs/other.mov")

        let result = try await box.scan(protected: ["home/Docs/KEEP"])

        #expect(result.files.map(\.path) == [box.path("home/Docs/other.mov")])
        #expect(result.filesRead == 1)
        #expect(try await box.found(protected: ["home/Docs/other.mov"]) == ["home/Docs/keep/x.mov"])
    }

    @Test func aFolderProtectedAboveHomeUnderAnotherNameCounts() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.file("home/Docs/x.mov")
        let config = Config(
            roots: [], protectedPaths: ["/System/Volumes/Data" + box.base], idleDays: 30, rules: [],
            fileRoots: [box.path("home/Docs")])
        try #require(FileManager.default.fileExists(atPath: config.protectedPaths[0]))

        let result = try await FileScanner(config: config, minimumSize: 50_000, home: box.home).scan()

        #expect(result.filesRead == 0)
        #expect(result.refusedRoots.map(\.reason) == ["pasta protegida"])
    }

    @Test func linksAreNotFollowed() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        let outside = try box.file("home/outside/x.mov")
        try FileManager.default.createSymbolicLink(
            atPath: box.path("home/Docs/folder"), withDestinationPath: box.path("home/outside"))
        try FileManager.default.createSymbolicLink(atPath: box.path("home/Docs/file.mov"), withDestinationPath: outside)

        #expect(try await box.found().isEmpty)
    }

    @Test func rootsThatMayNotBeReadAreRefusedWithAReason() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.file("elsewhere/x.mov")
        try box.file("home/Library/Caches/x.mov")
        try box.file("home/Docs/Photos.photoslibrary/originals/x.mov")
        try box.file("home/Docs/secret/in/x.mov")

        let result = try await box.scan(
            ["elsewhere", "home/Library/Caches", "home/Docs/Photos.photoslibrary/originals", "home/Docs/secret/in"],
            protected: ["home/Docs/secret"])

        #expect(result.files.isEmpty)
        #expect(result.filesRead == 0)
        #expect(result.refusedRoots.count == 4)
    }

    @Test func nestedRootsCountEachFileOnce() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.file("home/Docs/in/x.mov")
        #expect(try await box.found(["home/Docs", "home/Docs/in", "home"]) == ["home/Docs/in/x.mov"])
    }

    @Test func clonesAndHardLinksAreMarkedAsSharingSpace() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        let original = try box.file("home/Docs/linked.mov")
        #expect(link(original, box.path("home/Docs/again.mov")) == 0)
        let source = try box.file("home/Docs/source.mov")
        try #require(clonefile(source, box.path("home/Docs/clone.mov"), 0) == 0)
        try box.file("home/Docs/alone.mov")

        let shares = Dictionary(
            uniqueKeysWithValues: try await box.scan().files.map {
                (($0.path as NSString).lastPathComponent, $0.sharesSpace)
            })

        #expect(shares["linked.mov"] == true)
        #expect(shares["again.mov"] == true)
        #expect(shares["clone.mov"] == true)
        #expect(shares["alone.mov"] == false)
    }

    @Test func anUnreadableFolderIsReported() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.file("home/Docs/closed/x.mov")
        let closed = box.path("home/Docs/closed")
        #expect(chmod(closed, 0) == 0)
        defer { chmod(closed, 0o700) }

        #expect(try await box.scan().unreadable == [closed])
    }

    @Test func cancellationStopsTheScan() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.file("home/Docs/x.mov")
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await box.scan()
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func noFoldersMeansNothingIsRead() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.file("home/Docs/x.mov")
        #expect(try await box.scan([]).filesRead == 0)
    }
}

@Suite struct FileTrasherTests {
    @Test func movesToTheTrashAndRecordsIt() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        let path = try box.file("home/Docs/x.mov")
        try box.file("home/Docs/y.mov")
        let files = try await box.scan().files.filter { $0.path == path }

        let trasher = box.trasher()
        let results = try trasher.apply(trasher.review(files))

        guard case .trashed(let destination?) = try #require(results.first).outcome else {
            Issue.record("not trashed: \(results)")
            return
        }
        #expect(FileManager.default.fileExists(atPath: destination))
        #expect(!box.exists("home/Docs/x.mov"))
        #expect(box.exists("home/Docs/y.mov"))
        let entries = try box.history.entries()
        #expect(entries.map(\.outcome) == [.started, .trashed])
        #expect(entries.last?.path == path)
        #expect(entries.last?.trashPath == destination)
    }

    /// Each change happens between the scan and the review.
    @Test(arguments: ["content", "replaced", "link", "gone", "folderLink", "protected", "otherRoots", "repository", "locked", "hidden"])
    func refusesWhatChangedSinceTheScan(_ change: String) async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        let path = try box.file("home/Docs/in/x.mov")
        let files = try await box.scan().files
        #expect(files.count == 1)
        let manager = FileManager.default
        var trasher = box.trasher()
        switch change {
        case "content":
            try box.file("home/Docs/in/x.mov", kilobytes: 101)
        case "replaced":
            // Same size and date, another file.
            let date = try #require(manager.attributesOfItem(atPath: path)[.modificationDate] as? Date)
            try manager.moveItem(atPath: path, toPath: box.path("home/moved.mov"))
            try box.file("home/Docs/in/x.mov", byte: 9)
            try manager.setAttributes([.modificationDate: date], ofItemAtPath: path)
        case "link":
            try manager.moveItem(atPath: path, toPath: box.path("home/moved.mov"))
            try manager.createSymbolicLink(atPath: path, withDestinationPath: box.path("home/moved.mov"))
        case "gone":
            try manager.moveItem(atPath: path, toPath: box.path("home/moved.mov"))
        case "folderLink":
            // The very same file, reached through a link.
            try manager.moveItem(atPath: box.path("home/Docs/in"), toPath: box.path("home/moved"))
            try manager.createSymbolicLink(
                atPath: box.path("home/Docs/in"), withDestinationPath: box.path("home/moved"))
        case "protected":
            trasher = box.trasher(protected: ["home/Docs/in"])
        case "locked":
            #expect(chflags(path, UInt32(UF_IMMUTABLE)) == 0)
        case "hidden":
            #expect(chflags(path, UInt32(UF_HIDDEN)) == 0)
        case "otherRoots":
            try box.folder("home/Other")
            trasher = box.trasher(["home/Other"])
        default:
            try box.folder("home/Docs/in/.git")
        }

        defer { chflags(path, 0) }

        let review = try trasher.review(files)
        #expect(review.items.isEmpty)
        #expect(review.refused.map(\.path) == [path])

        // Even when it changes after the confirmation.
        let results = try trasher.apply(FileReview(items: files, refused: []))
        guard case .refused = try #require(results.first).outcome else {
            Issue.record("not refused: \(results)")
            return
        }
        #expect(try manager.contentsOfDirectory(atPath: box.path("trash")).isEmpty)
        #expect(try box.history.entries().isEmpty)
    }

    @Test func refusesAFileInUse() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        let path = try box.file("home/Docs/x.mov")
        let files = try await box.scan().files
        let reader = Process()
        reader.executableURL = URL(fileURLWithPath: "/usr/bin/tail")
        reader.arguments = ["-f", path]
        reader.standardOutput = FileHandle.nullDevice
        try reader.run()
        defer { reader.terminate() }

        var refused: [Refusal] = []
        for _ in 0..<20 where refused.isEmpty {
            refused = try box.trasher().review(files).refused
            if refused.isEmpty { usleep(100_000) }
        }
        #expect(refused.first?.reason.contains("tail") == true)
        #expect(box.exists("home/Docs/x.mov"))
    }

    @Test func theIndexerIsWaitedForNotClosed() {
        #expect(!OpenProcess(pid: 1, command: "mdworker_shared", path: "/x").refusal.contains("Feche"))
        #expect(OpenProcess(pid: 1, command: "tail", path: "/x").refusal.contains("Feche"))
    }

    @Test func aFileSwappedAtTheLastInstantIsReported() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.file("home/Docs/x.mov")
        let files = try await box.scan().files
        let aside = box.path("home/aside.mov")
        let trasher = box.trasher(beforeMoving: { url in
            try FileManager.default.moveItem(atPath: url.path, toPath: aside)
            try Data("other".utf8).write(to: url)
        })

        let results = try trasher.apply(FileReview(items: files, refused: []))

        guard case .partial = try #require(results.first).outcome else {
            Issue.record("not reported: \(results)")
            return
        }
        #expect(try box.history.entries().last?.outcome == .partial)
    }

    /// Between the history entry and the move, the last moment that can be checked.
    @Test func aFolderSwappedAfterTheHistoryEntryIsNotFollowed() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.file("home/Docs/in/x.mov")
        try box.file("home/secret/x.mov")
        let files = try await box.scan().files
        let folder = box.path("home/Docs/in")
        let aside = box.path("home/aside")
        let secret = box.path("home/secret")
        let trasher = FileTrasher(
            config: box.config(protected: ["home/secret"]), history: box.history,
            trash: { url in
                Issue.record("reached the Trash with \(url.path)")
                return nil
            }, inUse: InUseGuard(), home: box.home,
            willMove: {
                try? FileManager.default.moveItem(atPath: folder, toPath: aside)
                try? FileManager.default.createSymbolicLink(atPath: folder, withDestinationPath: secret)
            })

        let results = try trasher.apply(FileReview(items: files, refused: []))

        guard case .refused = try #require(results.first).outcome else {
            Issue.record("not refused: \(results)")
            return
        }
        #expect(box.exists("home/secret/x.mov") && box.exists("home/aside/x.mov"))
        #expect(try box.history.entries().map(\.outcome) == [.started, .failed])
    }

    @Test func cancellingStopsBetweenTwoFiles() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.file("home/Docs/a.mov", kilobytes: 200)
        try box.file("home/Docs/b.mov")
        let files = try await box.scan().files
        let trasher = box.trasher(beforeMoving: { _ in withUnsafeCurrentTask { $0?.cancel() } })

        let results = try await Task { try trasher.apply(FileReview(items: files, refused: [])) }.value

        #expect(results.map(\.file.path) == [box.path("home/Docs/a.mov")])
        #expect(!box.exists("home/Docs/a.mov"))
        #expect(box.exists("home/Docs/b.mov"))
    }

    @Test func aTrashThatFailsLeavesTheFileInPlace() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.file("home/Docs/x.mov")
        let files = try await box.scan().files
        let trasher = box.trasher(beforeMoving: { _ in throw CocoaError(.fileWriteNoPermission) })

        let results = try trasher.apply(FileReview(items: files, refused: []))

        guard case .failed = try #require(results.first).outcome else {
            Issue.record("not failed: \(results)")
            return
        }
        #expect(box.exists("home/Docs/x.mov"))
        #expect(try box.history.entries().last?.outcome == .failed)
    }

    @Test func nothingMovesWithoutAHistory() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.file("home/Docs/x.mov")
        let files = try await box.scan().files
        try box.folder("history.jsonl")

        #expect(throws: FileTrasher.Failure.self) {
            try box.trasher().apply(FileReview(items: files, refused: []))
        }
        #expect(box.exists("home/Docs/x.mov"))
    }
}

@Suite struct FileRootsTests {
    @Test func onlyTheHomeFolderAndExternalDisksAreAccepted() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.folder("home/Library")
        try box.folder("other")
        try FileManager.default.createSymbolicLink(
            atPath: box.path("home/system"), withDestinationPath: "/usr")

        try ConfigStore.validateFileRoots(
            [box.path("home"), box.path("home/Docs"), "/Volumes/Disk/Videos"], home: box.home)
        for root in ["/", "/Volumes", "/usr", "relative", box.path("other"), box.path("home/Library/Caches"),
            box.path("home/library"), box.path("home/system"), box.path("home/../other")]
        {
            #expect(throws: ConfigError.dangerousFileRoot(root)) {
                try ConfigStore.validateFileRoots([root], home: box.home)
            }
        }
    }

    @Test func areSavedWithoutTouchingTheOtherKeys() throws {
        try withTemporaryDirectory { directory in
            let file = directory.appendingPathComponent("config.json")
            try write(#"{"roots": [], "protectedPaths": ["/keep"], "idleDays": 7, "rules": []}"#, to: file)
            let before = try ConfigStore.userSettings(at: file)
            #expect(before.fileRoots.isEmpty)
            var after = before
            after.fileRoots = [FileManager.default.homeDirectoryForCurrentUser.path + "/Example"]

            try ConfigStore.saveUserSettings(after, replacing: before, at: file)

            #expect(try ConfigStore.userSettings(at: file) == after)
        }
    }
}
