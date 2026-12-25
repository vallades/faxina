import Darwin
import Foundation
import Testing

@testable import FaxinaCore

extension FileSandbox {
    func duplicates(protected: [String] = []) async throws -> DuplicateScanResult {
        try await DuplicateFinder(config: config(protected: protected), minimumSize: 50_000, home: home).scan()
    }

    func copies(of relative: String, protected: [String] = []) async throws -> DuplicateScanResult {
        try await DuplicateFinder(config: config(protected: protected), minimumSize: 50_000, home: home)
            .copies(of: URL(fileURLWithPath: path(relative)))
    }

    func clone(_ source: String, _ copy: String) throws {
        try folder((copy as NSString).deletingLastPathComponent)
        try #require(clonefile(path(source), path(copy), 0) == 0)
    }

    func date(_ relative: String, daysAgo: Double) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -daysAgo * 86_400)], ofItemAtPath: path(relative))
    }

    /// `a.mov` stays, `b.mov` goes.
    func pair() async throws -> DuplicateChoice {
        try file("home/Docs/in/a.mov")
        try file("home/Docs/out/b.mov")
        try date("home/Docs/in/a.mov", daysAgo: 9)
        let group = try #require(try await duplicates().groups.first)
        return group.choice(keeping: group.files[0])
    }
}

private func names(_ files: [FoundFile]) -> [String] { files.map { ($0.path as NSString).lastPathComponent } }

@Suite struct DuplicateFinderTests {
    @Test func groupsOnlyEqualContentAndSuggestsTheOldest() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        // Longer than both samples together, so that the middle counts.
        try box.file("home/Docs/new.mov", kilobytes: 300)
        try box.file("home/Docs/deep/old.mov", kilobytes: 300)
        try box.date("home/Docs/deep/old.mov", daysAgo: 30)
        try box.file("home/Docs/other.mov", kilobytes: 300, byte: 8)
        var middle = Data(repeating: 7, count: 300 * 1024)
        middle[150 * 1024] = 0
        try middle.write(to: URL(fileURLWithPath: box.path("home/Docs/almost.mov")))
        try box.file("home/Docs/x.zip", kilobytes: 100)
        try box.file("home/Docs/y.zip", kilobytes: 100)
        try box.file("home/Docs/small1.txt", kilobytes: 1)
        try box.file("home/Docs/small2.txt", kilobytes: 1)

        let result = try await box.duplicates()

        #expect(result.groups.map { names($0.files) } == [["old.mov", "new.mov"], ["x.zip", "y.zip"]])
        #expect(result.skipped == 0)
        #expect(result.groups[0].freed(keeping: result.groups[0].files[0]) == result.groups[0].files[1].size)
    }

    @Test func clonesStayBecauseRemovingThemFreesNothing() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.file("home/Docs/a.mov", kilobytes: 300)
        try box.clone("home/Docs/a.mov", "home/Docs/clone.mov")
        #expect(link(box.path("home/Docs/a.mov"), box.path("home/Docs/hard.mov")) == 0)
        try box.file("home/Docs/apart.mov", kilobytes: 300)
        try box.date("home/Docs/apart.mov", daysAgo: 30)
        try box.file("home/Docs/s1.zip", kilobytes: 100)
        try box.clone("home/Docs/s1.zip", "home/Docs/s2.zip")

        let groups = try await box.duplicates().groups

        let mixed = try #require(groups.first)
        #expect(!mixed.isAlreadyShared)
        // Older, yet keeping it would move three files instead of one.
        #expect(names(mixed.files).last == "apart.mov")
        #expect(names(mixed.choice(keeping: mixed.files[0]).remove) == ["apart.mov"])
        let apart = try #require(mixed.files.last)
        #expect(mixed.choice(keeping: apart).remove.count == 3)
        #expect(mixed.freed(keeping: apart) == apart.size)
        let shared = try #require(groups.last)
        #expect(groups.count == 2 && shared.isAlreadyShared)
        #expect(shared.freed(keeping: shared.files[0]) == 0)
    }

    /// A clone written to later is no longer a copy, nor the same storage.
    @Test func aChangedCloneIsAnotherFile() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.file("home/Docs/a.mov", kilobytes: 300)
        try box.clone("home/Docs/a.mov", "home/Docs/b.mov")
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: box.path("home/Docs/b.mov")))
        try handle.seek(toOffset: 150 * 1024)
        try handle.write(contentsOf: Data([1]))
        try handle.close()

        #expect(try await box.duplicates().groups.isEmpty)
        let files = try await box.scan().files
        #expect(!files[0].sharesStorage(with: files[1]))
    }

    @Test func leavesOutTheSamePlacesAsTheOtherScan() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        for path in ["a.mov", "repo/b.mov", "secret/c.mov", "Photos.photoslibrary/d.mov", ".e.mov"] {
            try box.file("home/Docs/" + path)
        }
        try box.folder("home/Docs/repo/.git")
        try FileManager.default.createSymbolicLink(
            atPath: box.path("home/Docs/link.mov"), withDestinationPath: box.path("home/Docs/a.mov"))
        try box.file("home/Docs/fork.mov")
        #expect(setxattr(box.path("home/Docs/fork.mov"), XATTR_RESOURCEFORK_NAME, "data", 4, 0, 0) == 0)

        let result = try await box.duplicates(protected: ["home/Docs/secret"])

        #expect(result.groups.isEmpty)
        #expect(result.skipped == 1)
    }

    @Test func checksOneFileOfAnySizeEvenOutsideTheFolders() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.file("home/Desk/mine.txt", kilobytes: 1)
        try box.file("home/Docs/copy.txt", kilobytes: 1)
        try box.file("home/Docs/other.txt", kilobytes: 1, byte: 8)
        try box.file("home/Docs/alone.txt", kilobytes: 2)

        let group = try #require(try await box.copies(of: "home/Desk/mine.txt").groups.first)
        // Only what is inside the folders can go, whatever is asked for.
        #expect(names(group.files) == ["mine.txt", "copy.txt"])
        #expect(names(group.choice(keeping: group.files[1]).remove) == ["copy.txt"])
        #expect(try await box.copies(of: "home/Docs/alone.txt").groups.isEmpty)
        #expect(try await box.copies(of: "home/Docs/copy.txt").groups.isEmpty)
    }

    @Test func refusesToCheckWhatItMayNotRead() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.file("home/Docs/secret/x.txt")
        try box.file("home/Library/x.txt")
        try box.file("home/Docs/fork.txt")
        #expect(setxattr(box.path("home/Docs/fork.txt"), XATTR_RESOURCEFORK_NAME, "data", 4, 0, 0) == 0)
        try box.file("home/Docs/other.txt")
        FileManager.default.createFile(atPath: box.path("home/Docs/empty.txt"), contents: Data())

        for path in ["home/Docs/secret/x.txt", "home/Library/x.txt", "home/Docs/empty.txt", "home/Docs", "home/gone"] {
            await #expect(throws: DuplicateFinder.Failure.self, "\(path)") {
                try await box.copies(of: path, protected: ["home/Docs/secret"])
            }
        }
        // Failing to read it is not the same as finding no copies.
        await #expect(throws: FileContent.Failure.self) { try await box.copies(of: "home/Docs/fork.txt") }
    }

    @Test func cancellationStopsTheReading() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.file("home/Docs/a.mov")
        try box.file("home/Docs/b.mov")
        let finder = DuplicateFinder(config: box.config(), minimumSize: 50_000, home: box.home)
        let task = Task {
            try await finder.scan { text in
                if text.hasPrefix("Lendo") { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}

@Suite struct DuplicateGroupTests {
    private func file(_ path: String, device: UInt64 = 1, inode: UInt64, days: Double = 0) -> FoundFile {
        FoundFile(
            path: path, size: 10, length: 10, modified: Date(timeIntervalSince1970: days * 86_400), lastUsed: nil,
            kind: .other, device: device, inode: inode, sharesSpace: false)
    }

    @Test func prefersTheCopyOnTheInternalDisk() {
        let group = DuplicateGroup(
            [file("/Volumes/X/old", device: 2, inode: 1), file("/new", inode: 1, days: 9)], homeDevice: 1)
        #expect(group.files.map(\.path) == ["/new", "/Volumes/X/old"])
    }

    @Test func aHugeGroupDoesNotTakeForever() {
        let files = (1...20_000).map { file("/\($0)", inode: UInt64($0)) }
        let elapsed = ContinuousClock().measure {
            let group = DuplicateGroup(files, homeDevice: 1)
            #expect(group.choice(keeping: group.files[0]).remove.count == 19_999)
        }
        // Comparing every pair took many times this.
        #expect(elapsed < .seconds(5))
    }

    @Test func theHomeDiskIsLocal() {
        #expect(FileExclusions.isLocal(NSHomeDirectory()) == true)
        #expect(FileExclusions.isLocal("/nothing/here") == nil)
    }
}

@Suite struct DuplicateTrasherTests {
    private func trashed(_ box: FileSandbox) throws -> Int {
        try FileManager.default.contentsOfDirectory(atPath: box.path("trash")).count
    }

    @Test func movesTheCopyAndKeepsTheOther() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        let choice = try await box.pair()

        let trasher = box.trasher()
        let review = try trasher.review([choice])
        #expect(review.keepers == [choice.remove[0].path: choice.keep])
        let results = try trasher.apply(review)

        guard case .trashed = try #require(results.first).outcome else {
            Issue.record("not trashed: \(results)")
            return
        }
        #expect(box.exists("home/Docs/in/a.mov") && !box.exists("home/Docs/out/b.mov"))
        let entries = try box.history.entries()
        #expect(entries.map(\.ruleID) == ["duplicado", "duplicado"])
        #expect(entries.last?.detail?.contains(choice.keep.path) == true)
    }

    @Test func neverMovesEveryCopy() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        let choice = try await box.pair()
        let crossed = [choice, DuplicateChoice(keep: choice.remove[0], remove: [choice.keep])]

        let trasher = box.trasher()
        let review = try trasher.review(crossed)
        #expect(review.items.isEmpty && review.refused.count == 2)

        // Even with a confirmation that should not exist.
        let all = [choice.keep, choice.remove[0]]
        let forged = FileReview(
            items: all, refused: [], keepers: [all[0].path: all[1], all[1].path: all[0]])
        for result in try trasher.apply(forged) {
            guard case .refused = result.outcome else {
                Issue.record("not refused: \(result)")
                return
            }
        }
        #expect(try trashed(box) == 0)
        #expect(try box.history.entries().isEmpty)
    }

    /// Each change happens to the copy that stays, after the confirmation.
    @Test(arguments: ["gone", "content", "replaced", "link", "protected", "hidden", "trash"])
    func refusesWhenTheKeptCopyNoLongerVouches(_ change: String) async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        var choice = try await box.pair()
        let path = choice.keep.path
        let manager = FileManager.default
        var trasher = box.trasher()
        let confirmed = try trasher.review([choice])
        #expect(confirmed.items.count == 1)
        switch change {
        case "gone":
            try manager.moveItem(atPath: path, toPath: box.path("home/aside.mov"))
        case "content":
            try box.file("home/Docs/in/a.mov", byte: 8)
        case "replaced":
            try manager.moveItem(atPath: path, toPath: box.path("home/aside.mov"))
            try box.file("home/Docs/in/a.mov")
            try manager.setAttributes([.modificationDate: choice.keep.modified], ofItemAtPath: path)
        case "link":
            try manager.moveItem(atPath: box.path("home/Docs/in"), toPath: box.path("home/aside"))
            try manager.createSymbolicLink(
                atPath: box.path("home/Docs/in"), withDestinationPath: box.path("home/aside"))
        case "hidden":
            #expect(chflags(path, UInt32(UF_HIDDEN)) == 0)
        case "protected":
            trasher = box.trasher(protected: ["home/Docs/in"])
        default:
            // Kept in a Trash, it is about to go too.
            try box.folder("home/.Trash")
            try manager.moveItem(atPath: path, toPath: box.path("home/.Trash/a.mov"))
            choice.keep.path = box.path("home/.Trash/a.mov")
        }
        let review = FileReview(
            items: confirmed.items, refused: [], keepers: [confirmed.items[0].path: choice.keep])

        guard case .refused = try #require(try trasher.apply(review).first).outcome else {
            Issue.record("not refused")
            return
        }
        #expect(try trasher.review([choice]).items.isEmpty)
        #expect(box.exists("home/Docs/out/b.mov"))
        #expect(try trashed(box) == 0)
    }

    /// Same length and dates, as a sloppy caller could pass: only the bytes tell.
    @Test func comparesTheContentRightBeforeMoving() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.file("home/Docs/a.mov", kilobytes: 300)
        var other = Data(repeating: 7, count: 300 * 1024)
        other[150 * 1024] = 0
        try other.write(to: URL(fileURLWithPath: box.path("home/Docs/b.mov")))
        let files = try await box.scan().files

        let trasher = box.trasher()
        let review = try trasher.review([DuplicateChoice(keep: files[0], remove: [files[1]])])
        #expect(review.items.count == 1)
        let results = try trasher.apply(review)

        guard case .refused(let reason) = try #require(results.first).outcome else {
            Issue.record("not refused: \(results)")
            return
        }
        #expect(reason.contains("conteúdo"))
        #expect(try trashed(box) == 0)
        #expect(try box.history.entries().isEmpty)
    }

    @Test func theKeptCopyIsCheckedAgainAfterTheHistoryEntry() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        let choice = try await box.pair()
        let (path, aside) = (choice.keep.path, box.path("home/aside.mov"))
        let trasher = box.trasher(willMove: { try? FileManager.default.moveItem(atPath: path, toPath: aside) })

        let results = try trasher.apply(trasher.review([choice]))

        guard case .refused = try #require(results.first).outcome else {
            Issue.record("not refused: \(results)")
            return
        }
        #expect(box.exists("home/Docs/out/b.mov"))
        #expect(try box.history.entries().map(\.outcome) == [.started, .failed])
    }

    @Test func aKeptCopyLostDuringTheMoveIsReported() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        let choice = try await box.pair()
        let (path, aside) = (choice.keep.path, box.path("home/aside.mov"))
        let trasher = box.trasher(beforeMoving: { _ in
            try FileManager.default.moveItem(atPath: path, toPath: aside)
        })

        let results = try trasher.apply(trasher.review([choice]))

        guard case .partial = try #require(results.first).outcome else {
            Issue.record("not reported: \(results)")
            return
        }
        #expect(try box.history.entries().last?.trashPath != nil)
        #expect(try trashed(box) == 1)
    }

    /// Comparing may take minutes: a program may open the copy meanwhile.
    @Test func aCopyOpenedDuringTheComparisonIsRefused() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        let choice = try await box.pair()
        let path = choice.remove[0].path
        let reader = Process()
        reader.executableURL = URL(fileURLWithPath: "/usr/bin/tail")
        reader.arguments = ["-f", path]
        reader.standardOutput = FileHandle.nullDevice
        reader.standardError = FileHandle.nullDevice
        defer { if reader.isRunning { reader.terminate() } }
        let process = reader
        let trasher = box.trasher(didCompare: {
            try? process.run()
            for _ in 0..<50 {
                if let users = try? InUseGuard().snapshot().users(of: path, project: path), !users.isEmpty { return }
                usleep(50_000)
            }
        })

        let results = try trasher.apply(trasher.review([choice]))

        guard case .refused(let reason) = try #require(results.first).outcome else {
            Issue.record("not refused: \(results)")
            return
        }
        #expect(reason.contains("tail"))
        #expect(try trashed(box) == 0)
    }

    /// Same size and date as before, other content.
    @Test func aDatePutBackDoesNotHideAChange() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        let choice = try await box.pair()
        let keep = choice.keep
        let trasher = box.trasher(willMove: {
            guard let handle = FileHandle(forWritingAtPath: keep.path) else { return }
            try? handle.write(contentsOf: Data([1]))
            try? handle.close()
            var info = stat()
            stat(keep.path, &info)
            var times = [timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)), timespec(tv_sec: 0, tv_nsec: 0)]
            let seconds = keep.modified.timeIntervalSince1970
            times[1].tv_sec = Int(seconds.rounded(.down))
            times[1].tv_nsec = Int(((seconds - seconds.rounded(.down)) * 1_000_000_000).rounded())
            utimensat(AT_FDCWD, keep.path, &times, 0)
        })

        let results = try trasher.apply(trasher.review([choice]))

        guard case .refused = try #require(results.first).outcome else {
            Issue.record("not refused: \(results)")
            return
        }
        #expect(try trashed(box) == 0)
    }

    @Test func stoppingDuringTheComparisonLeavesNoTrace() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        let choice = try await box.pair()
        let trasher = box.trasher()
        let review = try trasher.review([choice])

        let results = try await Task {
            try trasher.apply(review) { _ in withUnsafeCurrentTask { $0?.cancel() } }
        }.value

        #expect(results.isEmpty)
        #expect(try trashed(box) == 0)
        #expect(try box.history.entries().isEmpty)
    }
}
