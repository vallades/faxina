import Foundation
import Testing

@testable import FaxinaCore

/// Always with a fake home and fake Applications: the real ones are never read.
@Suite struct DiskScannerTests {
    private func scan(
        _ box: FileSandbox, protected: [String] = [], projects: [String] = [], minimum: Int64 = 1
    ) throws -> DiskUsage {
        var config = box.config(protected: protected)
        config.roots = projects.map(box.path)
        return try DiskScanner(
            config: config, home: box.home,
            applications: URL(fileURLWithPath: box.path("Applications"), isDirectory: true), minimumSize: minimum
        ).scan()
    }

    /// With the Trash readable, as with Full Disk Access.
    private func openBox() throws -> FileSandbox {
        let box = try FileSandbox()
        try box.folder("home/.Trash")
        return box
    }

    private func folder(_ path: String, _ box: FileSandbox, in usage: DiskUsage) -> DiskUsage.Folder? {
        usage.folders.first { $0.path == box.path(path) }
    }

    private let kilobytes: Int64 = 1024

    @Test func addsUpEachFolderWithWhatIsInside() throws {
        let box = try openBox()
        defer { box.remove() }
        try box.file("home/loose.txt", kilobytes: 40)
        try box.file("home/Movies/a.mov", kilobytes: 400)
        try box.file("home/Movies/trip/b.mov", kilobytes: 200)
        try box.file("Applications/Editor.app/Contents/MacOS/Editor", kilobytes: 300)

        let usage = try scan(box)

        #expect(usage.measured == 940 * kilobytes)
        #expect(folder("home", box, in: usage)?.files == 40 * kilobytes)
        #expect(folder("home/Movies", box, in: usage)?.size == 600 * kilobytes)
        #expect(folder("home/Movies", box, in: usage)?.files == 400 * kilobytes)
        #expect(folder("home/Movies/trip", box, in: usage)?.size == 200 * kilobytes)
        #expect(usage.folders[0].children.prefix(2).map { usage.folders[$0].path }
            == [box.path("home/Movies"), box.path("Applications")])
        #expect(usage.unreadable == 0 && !usage.limited)
        // Nothing is lost between the levels.
        for folder in usage.folders where folder.status == .read {
            #expect(folder.size == folder.files + folder.smaller
                + folder.children.reduce(0) { $0 + usage.folders[$1].size })
        }
    }

    @Test func matchesDu() throws {
        let box = try openBox()
        defer { box.remove() }
        for number in 0..<30 { try box.file("home/Docs/\(number % 5)/\(number).bin", kilobytes: number * 7 + 1) }
        try FileManager.default.linkItem(atPath: box.path("home/Docs/0/0.bin"), toPath: box.path("home/hard.bin"))

        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/du")
        process.arguments = ["-sk", box.path("home")]
        process.standardOutput = output
        try process.run()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()

        #expect(try scan(box).measured == Int64(text.prefix { $0.isNumber })! * kilobytes)
    }

    @Test func clonesCountOnce() throws {
        let box = try openBox()
        defer { box.remove() }
        try box.file("home/Docs/a.bin", kilobytes: 800)
        try FileManager.default.copyItem(atPath: box.path("home/Docs/a.bin"), toPath: box.path("home/Docs/b.bin"))
        #expect(try scan(box).measured == 800 * kilobytes)
    }

    @Test func tellsWhatEachThingIs() throws {
        let box = try openBox()
        defer { box.remove() }
        try box.file("home/Movies/a.mov", kilobytes: 100)
        try box.file("home/Movies/Cut.fcpbundle/data", kilobytes: 20)
        try box.file("home/Docs/a.pdf", kilobytes: 200)
        try box.file("home/Pictures/a.jpg", kilobytes: 40)
        try box.file("home/Music/a.mp3", kilobytes: 8)
        // A repository, also when `.git` is a file, and a chosen folder of projects.
        try box.file("home/Code/one/.git/HEAD", kilobytes: 4)
        try box.file("home/Code/one/clip.mov", kilobytes: 300)
        try box.file("home/Code/two/.git", kilobytes: 4)
        try box.file("home/Code/two/deep/b.pdf", kilobytes: 80)
        try box.file("home/Work/plan.pdf", kilobytes: 12)
        try box.file("home/Applications/Tool.app/tool", kilobytes: 60)
        try box.file("Applications/Player.app/intro.mov", kilobytes: 500)
        try box.file("home/Library/Caches/movie.mov", kilobytes: 700)
        try box.file("home/.cache/x.pdf", kilobytes: 16)
        // Settings kept in a repository do not make the whole home a project.
        try box.file("home/.git/HEAD", kilobytes: 4)

        let found = try scan(box, projects: ["home/Work"]).categories

        #expect(found[.videos] == 120 * kilobytes)
        #expect(found[.photosAndDocuments] == 240 * kilobytes)
        #expect(found[.projects] == (4 + 300 + 4 + 80 + 12) * kilobytes)
        #expect(found[.applications] == 560 * kilobytes)
        #expect(found[.other] == (8 + 700 + 16 + 4) * kilobytes)
    }

    @Test func aProtectedFolderIsShownAndNotRead() throws {
        let box = try openBox()
        defer { box.remove() }
        try box.file("home/Docs/secret/a.bin", kilobytes: 500)
        try box.file("home/Docs/b.bin", kilobytes: 100)
        // Whoever reads it fails to, and says so.
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: box.path("home/Docs/secret"))
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: box.path("home/Docs/secret"))
        }

        let usage = try scan(box, protected: ["home/docs/SECRET"], minimum: 1_000_000)

        #expect(usage.measured == 100 * kilobytes && usage.unreadable == 0)
        // Small folders are only added up, so look at it with every folder listed.
        let all = try scan(box, protected: ["home/docs/SECRET"])
        #expect(folder("home/Docs/secret", box, in: all)?.status == .protected)
        #expect(folder("home/Docs/secret", box, in: all)?.size == 0)
        #expect(folder("home/Docs", box, in: all)?.size == 100 * kilobytes)
    }

    @Test(arguments: ["", "home"])
    func aProtectedHomeIsNotRead(_ protected: String) throws {
        let box = try openBox()
        defer { box.remove() }
        #expect(throws: DiskScanError.homeProtected) { try scan(box, protected: [protected]) }
    }

    @Test func protectedApplicationsAreNotRead() throws {
        let box = try openBox()
        defer { box.remove() }
        try box.file("Applications/Player.app/x", kilobytes: 500)
        let usage = try scan(box, protected: ["Applications"])
        #expect(usage.measured == 0)
        #expect(folder("Applications", box, in: usage)?.status == .protected)
    }

    /// Reading them would make macOS ask about photos, contacts, other apps…
    @Test func withoutFullAccessPrivatePlacesAreNotEvenTried() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.file("home/Library/Caches/x.bin", kilobytes: 500)
        try box.file("home/Pictures/Photos.photoslibrary/x.jpg", kilobytes: 300)
        try box.file("home/Pictures/y.jpg", kilobytes: 100)

        let usage = try scan(box)

        #expect(usage.limited && usage.measured == 100 * kilobytes)
        #expect(folder("home/Library", box, in: usage)?.status == .needsAccess)
        #expect(folder("home/Pictures/Photos.photoslibrary", box, in: usage)?.status == .needsAccess)

        try box.folder("home/.Trash")
        #expect(try scan(box).measured == 900 * kilobytes)
        // A protected Trash is not opened to find out: something else may tell.
        #expect(try scan(box, protected: ["home/.Trash"]).limited)
        try box.folder("home/Library/Application Support/com.apple.TCC")
        #expect(try !scan(box, protected: ["home/.Trash"]).limited)
    }

    @Test func aTrashThatMacOSKeepsClosedIsNotAnError() throws {
        let box = try openBox()
        defer { box.remove() }
        chmod(box.path("home/.Trash"), 0)
        defer { chmod(box.path("home/.Trash"), 0o755) }

        let usage = try scan(box)

        #expect(usage.limited && usage.unreadable == 0)
        #expect(folder("home/.Trash", box, in: usage)?.status == .needsAccess)
    }

    /// Caches come and go while it runs.
    @Test func foldersRemovedMeanwhileAreNotAnError() throws {
        let box = try openBox()
        defer { box.remove() }
        for number in 0..<1500 { try box.folder("home/Docs/\(number)") }
        let scanner = DiskScanner(
            config: box.config(), home: box.home, applications: URL(fileURLWithPath: box.path("Applications")))
        let docs = box.path("home/Docs")
        let usage = try scanner.scan { _ in try? FileManager.default.removeItem(atPath: docs) }
        #expect(!box.exists("home/Docs"))
        #expect(usage.unreadable == 0)
    }

    @Test func aProtectedFolderThatTookAnotherNameIsNotRead() throws {
        let box = try openBox()
        defer { box.remove() }
        try box.file("home/secret/x.bin", kilobytes: 300)
        for number in 0..<1500 { try box.folder("home/Docs/\(number)") }
        let scanner = DiskScanner(
            config: box.config(protected: ["home/secret"]), home: box.home,
            applications: URL(fileURLWithPath: box.path("Applications")))
        let usage = try scanner.scan { _ in
            for number in 0..<1500 {
                let place = box.path("home/Docs/\(number)")
                // Only an empty folder gives its place: put it over all, one by one.
                if rename(box.path("home/secret"), place) == 0 { return }
            }
        }
        #expect(!box.exists("home/secret"))
        #expect(usage.measured == 0)
    }

    @Test func aProtectedFileIsNotCounted() throws {
        let box = try openBox()
        defer { box.remove() }
        try box.file("home/Docs/secret.bin", kilobytes: 300)
        try box.file("home/Docs/x.bin", kilobytes: 100)
        #expect(try scan(box, protected: ["home/Docs/secret.bin"]).measured == 100 * kilobytes)
    }

    @Test func theSameFolderCountsOnce() throws {
        let box = try openBox()
        defer { box.remove() }
        try box.file("home/Applications/Tool.app/x", kilobytes: 300)
        let usage = try DiskScanner(
            config: box.config(), home: box.home, applications: box.home.appendingPathComponent("Applications")
        ).scan()
        #expect(usage.measured == 300 * kilobytes)
    }

    @Test func linksAreNotFollowed() throws {
        let box = try openBox()
        defer { box.remove() }
        try box.file("outside/x.bin", kilobytes: 500)
        try FileManager.default.createSymbolicLink(
            atPath: box.path("home/Docs/link"), withDestinationPath: box.path("outside"))
        try FileManager.default.createSymbolicLink(
            atPath: box.path("Applications"), withDestinationPath: box.path("outside"))
        // Applications itself may be a link: it is measured where it is.
        let usage = try scan(box)
        #expect(folder("home/Docs", box, in: usage) == nil)
        #expect(usage.measured == 500 * kilobytes)
    }

    @Test func whatCannotBeReadIsReported() throws {
        let box = try openBox()
        defer { box.remove() }
        try box.file("home/Docs/closed/x.bin")
        try box.file("home/Docs/Some.app/closed/x.bin")
        try box.file("home/Docs/Some.app/y.bin", kilobytes: 12)
        let closed = ["home/Docs/closed", "home/Docs/Some.app/closed"].map(box.path)
        for path in closed { try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path) }
        defer {
            for path in closed { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path) }
        }

        let usage = try scan(box)

        #expect(usage.unreadable == 2)
        #expect(folder("home/Docs/closed", box, in: usage)?.status == .unreadable)
        #expect(folder("home/Docs/Some.app", box, in: usage)?.status == .read)
        #expect(folder("home/Docs/Some.app", box, in: usage)?.size == 12 * kilobytes)
    }

    @Test func smallFoldersAreOnlyAddedUpAndPackagesHaveNothingInside() throws {
        let box = try openBox()
        defer { box.remove() }
        try box.file("home/Docs/big/x.bin", kilobytes: 2000)
        for number in 0..<3 { try box.file("home/Docs/small\(number)/x.bin", kilobytes: 100) }
        try box.file("home/Docs/A.app/Contents/x.bin", kilobytes: 3000)

        let usage = try scan(box, minimum: 1_000_000)

        let docs = try #require(folder("home/Docs", box, in: usage))
        #expect(docs.smaller == 300 * kilobytes && docs.size == 5300 * kilobytes)
        #expect(docs.children.map { usage.folders[$0].name } == ["A.app", "big"])
        let package = try #require(folder("home/Docs/A.app", box, in: usage))
        #expect(package.isPackage && package.children.isEmpty)
    }

    @Test func veryDeepFoldersDoNotStopIt() throws {
        let box = try openBox()
        defer {
            // Foundation gives up on paths this long.
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/rm")
            process.arguments = ["-rf", box.base]
            try? process.run()
            process.waitUntilExit()
        }
        // Longer than any path the system accepts at once.
        var descriptor = open(box.path("home/Docs"), O_RDONLY | O_DIRECTORY)
        for _ in 0..<70 {
            try #require(mkdirat(descriptor, "a-long-enough-name", 0o755) == 0)
            let next = openat(descriptor, "a-long-enough-name", O_RDONLY | O_DIRECTORY)
            close(descriptor)
            descriptor = next
        }
        let file = openat(descriptor, "x.bin", O_WRONLY | O_CREAT, 0o644)
        let bytes = [UInt8](repeating: 1, count: 8192)
        try #require(write(file, bytes, bytes.count) == bytes.count)
        close(file)
        close(descriptor)

        let usage = try scan(box)

        #expect(usage.folders.count > 70 && usage.unreadable == 0)
        #expect(usage.measured == 8192)
    }

    @Test func canBeCancelled() async throws {
        let box = try openBox()
        defer { box.remove() }
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try scan(box)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func theRestIsWhatIsInUseAndWasNotMeasured() throws {
        let box = try openBox()
        defer { box.remove() }
        try box.file("home/Docs/x.bin", kilobytes: 100)
        let usage = try scan(box)
        let measured = usage.measured
        #expect(usage.rest(of: DiskSpace(total: measured * 10, free: measured * 4)) == measured * 5)
        // What macOS can free by itself may have been measured too.
        #expect(usage.rest(of: DiskSpace(total: measured * 10, free: measured * 10)) == 0)
        #expect(DiskSpace(total: 10, free: 20).used == 0)
        #expect(DiskSpace.read(at: box.home)?.total ?? 0 > 0)
        #expect(DiskSpace.read(at: URL(fileURLWithPath: box.path("missing"))) == nil)
    }
}
