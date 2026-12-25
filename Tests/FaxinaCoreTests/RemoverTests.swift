import Darwin
import Foundation
import Testing

@testable import FaxinaCore

/// Everything lives in one throwaway folder: the target is `tree`, and whatever
/// must survive goes beside it. No test ever uses the system Trash.
private struct Fixture {
    let box: SafetySandbox
    /// Resolved: the default temporary folder goes through a link, which is refused.
    let root: String

    init() throws {
        box = try SafetySandbox()
        let resolved = try #require(realpath(box.url.path, nil))
        defer { free(resolved) }
        root = String(cString: resolved)
    }

    func path(_ relative: String) -> String { root + "/" + relative }

    func exists(_ relative: String) -> Bool {
        var info = stat()
        return lstat(path(relative), &info) == 0
    }

    func contents(_ relative: String) throws -> String {
        try String(contentsOfFile: path(relative), encoding: .utf8)
    }

    func info(_ relative: String) throws -> stat {
        var info = stat()
        try #require(lstat(path(relative), &info) == 0)
        return info
    }

    /// Both must be taken after the files were created. The pauses keep later
    /// changes strictly after the date.
    func snapshot(_ relative: String = "tree") throws -> (identity: FileIdentity, date: Date) {
        usleep(20_000)
        let date = Date()
        let identity = try PathGuard.identity(of: URL(fileURLWithPath: path(relative)))
        usleep(20_000)
        return (identity, date)
    }
}

private let noTrash: Remover.Trash = { url in
    Issue.record("a Lixeira não deveria ser chamada")
    throw CocoaError(.featureUnsupported)
}

private func trash(into folder: String) -> Remover.Trash {
    { url in
        let destination = folder + "/" + url.lastPathComponent
        guard rename(url.path, destination) == 0 else { throw POSIXError(.EIO) }
        return URL(fileURLWithPath: destination)
    }
}

/// The three operations must refuse in the same way.
private func expectRefusal(
    _ expected: RemoverError, _ path: String, _ identity: FileIdentity, _ date: Date,
    sourceLocation: SourceLocation = #_sourceLocation
) {
    let remover = Remover(trash: noTrash)
    #expect(throws: expected, sourceLocation: sourceLocation) {
        try remover.inspect(path, expecting: identity, changedAfter: date)
    }
    #expect(throws: expected, sourceLocation: sourceLocation) {
        try remover.delete(path, expecting: identity)
    }
    #expect(throws: expected, sourceLocation: sourceLocation) {
        _ = try remover.moveToTrash(path, expecting: identity)
    }
}

private func isPartialFailure(_ error: any Error, partial expected: Bool) -> Bool {
    if case RemoverError.failed(_, _, let partial) = error { return partial == expected }
    return false
}

@Suite struct RemoverTests {
    @Test func deletesTheFolderAndNothingElse() throws {
        let fixture = try Fixture()
        try fixture.box.file("tree/package/lib/index.js")
        try fixture.box.file("tree/package/.hidden")
        try fixture.box.file("tree/name with spaces/café")
        try fixture.box.directory("tree/empty/deeper")
        try #require(symlink("missing", fixture.path("tree/broken")) == 0)
        try #require(mkfifo(fixture.path("tree/pipe"), 0o644) == 0)
        try fixture.box.file("sibling", "kept")
        let (identity, date) = try fixture.snapshot()

        let remover = Remover(trash: noTrash)
        try remover.inspect(fixture.path("tree"), expecting: identity, changedAfter: date)
        #expect(fixture.exists("tree/package/lib/index.js"))
        try remover.delete(fixture.path("tree"), expecting: identity)

        #expect(!fixture.exists("tree"))
        #expect(try fixture.contents("sibling") == "kept")
    }

    @Test func linksInsideAreRemovedAndNeverFollowed() throws {
        let fixture = try Fixture()
        try fixture.box.file("outside/deep/file", "kept")
        try fixture.box.directory("tree/sub")
        for (link, destination) in [
            ("tree/to-folder", "outside"), ("tree/sub/to-file", "outside/deep/file"), ("tree/to-root", ""),
        ] {
            try #require(symlink(fixture.path(destination), fixture.path(link)) == 0)
        }
        try #require(symlink("../outside", fixture.path("tree/relative")) == 0)
        let (identity, date) = try fixture.snapshot()

        let remover = Remover(trash: noTrash)
        try remover.inspect(fixture.path("tree"), expecting: identity, changedAfter: date)
        try remover.delete(fixture.path("tree"), expecting: identity)

        #expect(!fixture.exists("tree"))
        #expect(try fixture.contents("outside/deep/file") == "kept")
    }

    @Test func refusesATargetThatIsALink() throws {
        let fixture = try Fixture()
        try fixture.box.file("real/file")
        try #require(symlink(fixture.path("real"), fixture.path("tree")) == 0)
        let (identity, date) = try fixture.snapshot()

        expectRefusal(.symbolicLink(fixture.path("tree")), fixture.path("tree"), identity, date)

        #expect(fixture.exists("real/file"))
        #expect(fixture.exists("tree"))
    }

    @Test func refusesAPathThroughALink() throws {
        let fixture = try Fixture()
        try fixture.box.file("real/project/tree/file")
        try #require(symlink(fixture.path("real"), fixture.path("alias")) == 0)
        let (identity, date) = try fixture.snapshot("real/project/tree")
        let path = fixture.path("alias/project/tree")

        expectRefusal(.symbolicLink(path), path, identity, date)

        #expect(fixture.exists("real/project/tree/file"))
    }

    @Test func refusesWhatIsNotTheExpectedFolder() throws {
        let fixture = try Fixture()
        try fixture.box.file("file")
        try fixture.box.file("tree/file")
        let (identity, date) = try fixture.snapshot()

        let file = try fixture.snapshot("file")
        expectRefusal(.symbolicLink(fixture.path("file")), fixture.path("file"), file.identity, date)
        expectRefusal(.changed(fixture.path("gone")), fixture.path("gone"), identity, date)
        for path in ["tree", fixture.path("tree/../tree"), "/", "/tmp", ""] {
            expectRefusal(.failed(path: path, detail: "caminho inválido", partial: false), path, identity, date)
        }
        #expect(fixture.exists("tree/file"))
    }

    @Test func refusesAFolderThatChangedSinceTheScan() throws {
        let fixture = try Fixture()
        try fixture.box.file("tree/file")
        let (identity, date) = try fixture.snapshot()

        try fixture.box.file("tree/new")
        expectRefusal(.changed(fixture.path("tree")), fixture.path("tree"), identity, date)

        // Replaced by another folder with the same name.
        try #require(rename(fixture.path("tree"), fixture.path("old")) == 0)
        try fixture.box.file("tree/file")
        expectRefusal(.changed(fixture.path("tree")), fixture.path("tree"), identity, date)

        #expect(fixture.exists("tree/file"))
        #expect(fixture.exists("old/new"))
    }

    @Test(arguments: ["write", "add", "rename", "mode"])
    func inspectSeesDeepChanges(change: String) throws {
        let fixture = try Fixture()
        try fixture.box.file("tree/a/b/c/file")
        let (identity, date) = try fixture.snapshot()
        let remover = Remover(trash: noTrash)
        try remover.inspect(fixture.path("tree"), expecting: identity, changedAfter: date)

        switch change {
        case "write": try Data("new".utf8).write(to: fixture.box.path("tree/a/b/c/file"))
        case "add": try fixture.box.file("tree/a/b/c/new")
        case "rename": try #require(rename(fixture.path("tree/a/b/c/file"), fixture.path("tree/a/b/c/other")) == 0)
        default: try #require(chmod(fixture.path("tree/a/b/c/file"), 0o600) == 0)
        }

        #expect(throws: RemoverError.changed(fixture.path("tree"))) {
            try remover.inspect(fixture.path("tree"), expecting: identity, changedAfter: date)
        }
    }

    @Test func identitySurvivesThePlanFile() throws {
        let fixture = try Fixture()
        try fixture.box.file("tree/file")
        var (identity, date) = try fixture.snapshot()
        identity.changeTime = try #require(PlanDate.date(from: PlanDate.string(from: identity.changeTime)))

        try Remover(trash: noTrash).inspect(fixture.path("tree"), expecting: identity, changedAfter: date)
    }

    @Test func linksAddedOrRemovedElsewhereAreNotAChange() throws {
        let fixture = try Fixture()
        try fixture.box.file("store/file")
        try fixture.box.directory("tree")
        try #require(link(fixture.path("store/file"), fixture.path("tree/file")) == 0)
        try #require(link(fixture.path("store/file"), fixture.path("store/second")) == 0)
        let (identity, date) = try fixture.snapshot()

        try #require(link(fixture.path("store/file"), fixture.path("store/third")) == 0)
        try #require(unlink(fixture.path("store/second")) == 0)
        // Without this the test would prove nothing.
        #expect(OpenFolder.date(try fixture.info("tree/file").st_ctimespec) > date)

        try Remover(trash: noTrash).inspect(fixture.path("tree"), expecting: identity, changedAfter: date)
    }

    @Test func writingThroughAnotherLinkIsAChange() throws {
        let fixture = try Fixture()
        try fixture.box.file("store/file")
        try fixture.box.directory("tree")
        try #require(link(fixture.path("store/file"), fixture.path("tree/file")) == 0)
        let (identity, date) = try fixture.snapshot()

        // In place: an atomic write would break the link instead.
        let handle = try FileHandle(forWritingTo: fixture.box.path("store/file"))
        try handle.write(contentsOf: Data("new".utf8))
        try handle.close()

        #expect(throws: RemoverError.changed(fixture.path("tree"))) {
            try Remover(trash: noTrash).inspect(fixture.path("tree"), expecting: identity, changedAfter: date)
        }
    }

    @Test func clonesMadeAndRemovedElsewhereAreNotAChange() throws {
        let fixture = try Fixture()
        try fixture.box.file("tree/file", String(repeating: "a", count: 100_000))
        try fixture.box.file("source", String(repeating: "b", count: 100_000))
        try #require(clonefile(fixture.path("source"), fixture.path("tree/cloned"), 0) == 0)
        let (identity, date) = try fixture.snapshot()

        // Both sides of a clone: the folder holds the original of one and the copy of the other.
        try #require(clonefile(fixture.path("tree/file"), fixture.path("copy"), 0) == 0)
        try Data("new".utf8).write(to: fixture.box.path("copy"))
        try #require(unlink(fixture.path("copy")) == 0)
        try #require(unlink(fixture.path("source")) == 0)

        try Remover(trash: noTrash).inspect(fixture.path("tree"), expecting: identity, changedAfter: date)
    }

    @Test func hardLinkedFileSurvivesOutside() throws {
        let fixture = try Fixture()
        try fixture.box.file("outside", "kept")
        try fixture.box.directory("tree")
        try #require(link(fixture.path("outside"), fixture.path("tree/linked")) == 0)
        let (identity, _) = try fixture.snapshot()

        try Remover(trash: noTrash).delete(fixture.path("tree"), expecting: identity)

        #expect(!fixture.exists("tree"))
        #expect(try fixture.contents("outside") == "kept")
    }

    /// More levels than the default limit of open files, then far past `PATH_MAX`.
    /// Short names keep the first quick to walk and the second shallow: other tests
    /// look at what this process has open.
    @Test(arguments: [(400, 1), (8, 200)])
    func veryDeepTree(levels: Int, nameLength: Int) throws {
        let fixture = try Fixture()
        try fixture.box.file("outside", "kept")
        try fixture.box.directory("tree")
        let name = String(repeating: "d", count: nameLength)
        var descriptor = open(fixture.path("tree"), O_RDONLY | O_DIRECTORY)
        for _ in 0..<levels {
            try #require(mkdirat(descriptor, name, 0o755) == 0)
            let next = openat(descriptor, name, O_RDONLY | O_DIRECTORY)
            close(descriptor)
            descriptor = next
        }
        try #require(symlinkat(fixture.path("outside"), descriptor, "link") == 0)
        let file = openat(descriptor, "deep", O_CREAT | O_WRONLY, 0o644)
        try #require(file >= 0)
        close(file)
        close(descriptor)
        let (identity, date) = try fixture.snapshot()

        let remover = Remover(trash: noTrash)
        try remover.inspect(fixture.path("tree"), expecting: identity, changedAfter: date)
        try remover.delete(fixture.path("tree"), expecting: identity)

        #expect(!fixture.exists("tree"))
        #expect(try fixture.contents("outside") == "kept")
    }

    @Test func targetPathLongerThanPathMax() throws {
        let fixture = try Fixture()
        let name = String(repeating: "p", count: 200)
        var descriptor = open(fixture.root, O_RDONLY | O_DIRECTORY)
        var path = fixture.root
        for _ in 0..<8 {
            try #require(mkdirat(descriptor, name, 0o755) == 0)
            let next = openat(descriptor, name, O_RDONLY | O_DIRECTORY)
            close(descriptor)
            descriptor = next
            path += "/" + name
        }
        // `removeItem`, which empties the sandbox at exit, cannot reach this deep.
        defer {
            close(descriptor)
            let top = fixture.path(name)
            if let identity = try? PathGuard.identity(of: URL(fileURLWithPath: top)) {
                #expect(throws: Never.self) { try Remover(trash: noTrash).delete(top, expecting: identity) }
            }
        }
        try #require(mkdirat(descriptor, "tree", 0o755) == 0)
        var info = stat()
        try #require(fstatat(descriptor, "tree", &info, 0) == 0)
        let identity = FileIdentity(
            device: UInt64(info.st_dev), inode: info.st_ino, changeTime: OpenFolder.date(info.st_ctimespec))

        try Remover(trash: noTrash).delete(path + "/tree", expecting: identity)

        #expect(fstatat(descriptor, "tree", &info, 0) != 0)
    }

    @Test func largeFolderIsEmptiedCompletely() throws {
        let fixture = try Fixture()
        try fixture.box.directory("tree/many")
        for index in 0..<4000 {
            let descriptor = open(fixture.path("tree/many/file-with-a-long-name-\(index)"), O_CREAT | O_WRONLY, 0o644)
            try #require(descriptor >= 0)
            close(descriptor)
        }
        let (identity, _) = try fixture.snapshot()

        try Remover(trash: noTrash).delete(fixture.path("tree"), expecting: identity)

        #expect(!fixture.exists("tree"))
    }

    @Test(arguments: [false, true])
    func readOnlyFolderIsRefusedBeforeAnythingGoes(somethingBefore: Bool) throws {
        let fixture = try Fixture()
        if somethingBefore { try fixture.box.file("tree/a-file") }
        try fixture.box.file("tree/locked/file", "kept")
        try #require(chmod(fixture.path("tree/locked"), 0o555) == 0)
        defer { chmod(fixture.path("tree/locked"), 0o755) }
        let (identity, _) = try fixture.snapshot()

        #expect {
            try Remover(trash: noTrash).delete(fixture.path("tree"), expecting: identity)
        } throws: { isPartialFailure($0, partial: false) }

        #expect(try fixture.info("tree/locked").st_mode & 0o777 == 0o555)
        #expect(try fixture.contents("tree/locked/file") == "kept")
        #expect(fixture.exists("tree/a-file") == somethingBefore)
    }

    @Test(arguments: [mode_t(0), 0o444, 0o111])
    func unreadableFolderMeansNothingIsRemoved(mode: mode_t) throws {
        try #require(getuid() != 0)
        let fixture = try Fixture()
        try fixture.box.file("tree/a-file")
        try fixture.box.file("tree/locked/file")
        try #require(chmod(fixture.path("tree/locked"), mode) == 0)
        defer { chmod(fixture.path("tree/locked"), 0o755) }
        let (identity, date) = try fixture.snapshot()
        let expected = RemoverError.failed(path: fixture.path("tree"), detail: "sem permissão", partial: false)

        expectRefusal(expected, fixture.path("tree"), identity, date)

        #expect(fixture.exists("tree/a-file"))
        #expect(try fixture.info("tree/locked").st_mode & 0o777 == mode)
    }

    @Test func lockedItemIsRefusedBeforeAnythingGoes() throws {
        let fixture = try Fixture()
        try fixture.box.file("tree/a.txt")
        try fixture.box.file("tree/locked.txt")
        #expect(chflags(fixture.path("tree/locked.txt"), UInt32(UF_IMMUTABLE)) == 0)
        defer { chflags(fixture.path("tree/locked.txt"), 0) }
        let (identity, _) = try fixture.snapshot()

        #expect {
            try Remover(trash: { _ in nil }).delete(fixture.path("tree"), expecting: identity)
        } throws: { isPartialFailure($0, partial: false) }
        #expect(fixture.exists("tree/a.txt"))
    }

    @Test(arguments: [["chflags", "uchg", "."], ["chflags", "uappnd", "."], ["chmod", "555", "."],
                      ["chmod", "+a", "everyone deny delete", "tree"]])
    func aTargetThatCannotBeRemovedIsNotEmptied(command: [String]) throws {
        let fixture = try Fixture()
        try fixture.box.file("project/tree/a.txt")
        /// Runs a system tool on a folder of the sandbox.
        func run(_ arguments: [String]) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: arguments[0] == "chmod" ? "/bin/chmod" : "/usr/bin/chflags")
            process.arguments = arguments.dropFirst().dropLast() + [
                fixture.path(arguments.last == "." ? "project" : "project/tree")
            ]
            try process.run()
            process.waitUntilExit()
            try #require(process.terminationStatus == 0)
        }
        try run(command)
        defer {
            _ = try? run(["chflags", "nouchg,nouappnd", "."])
            _ = try? run(["chmod", "755", "."])
            _ = try? run(["chmod", "-N", "tree"])
        }
        let (identity, date) = try fixture.snapshot("project/tree")
        let remover = Remover(trash: noTrash)

        for attempt in [
            { try remover.inspect(fixture.path("project/tree"), expecting: identity, changedAfter: date, forDeletion: true) },
            { try remover.delete(fixture.path("project/tree"), expecting: identity) },
        ] {
            #expect { try attempt() } throws: { isPartialFailure($0, partial: false) }
        }
        #expect(fixture.exists("project/tree/a.txt"))
    }

    @Test func deleteLooksAtChangeTimesAgain() throws {
        let fixture = try Fixture()
        try fixture.box.file("tree/sub/a.txt")
        let (identity, date) = try fixture.snapshot()
        try fixture.box.file("tree/sub/new-work.txt")

        #expect(throws: RemoverError.changed(fixture.path("tree"))) {
            try Remover(trash: { _ in nil }).delete(fixture.path("tree"), expecting: identity, changedAfter: date)
        }
        #expect(fixture.exists("tree/sub/a.txt"))
        #expect(fixture.exists("tree/sub/new-work.txt"))
    }

    @Test func movesToTheTrash() throws {
        let fixture = try Fixture()
        try fixture.box.file("tree/sub/file", "kept")
        try fixture.box.directory("bin")
        let (identity, _) = try fixture.snapshot()

        let remover = Remover(trash: trash(into: fixture.path("bin")))
        let destination = try remover.moveToTrash(fixture.path("tree"), expecting: identity)

        #expect(destination?.path == fixture.path("bin/tree"))
        #expect(!fixture.exists("tree"))
        #expect(try fixture.contents("bin/tree/sub/file") == "kept")
    }

    @Test func trashFailureLeavesTheFolder() throws {
        let fixture = try Fixture()
        try fixture.box.file("tree/file", "kept")
        let (identity, _) = try fixture.snapshot()
        let remover = Remover(trash: { _ in throw POSIXError(.EACCES) })

        #expect(throws: RemoverError.failed(path: fixture.path("tree"), detail: "sem permissão", partial: false)) {
            _ = try remover.moveToTrash(fixture.path("tree"), expecting: identity)
        }
        #expect(try fixture.contents("tree/file") == "kept")
    }
}

/// Something else rewrites the tree while it is being removed.
@Suite struct RemoverRaceTests {
    @Test func parentSwappedForALinkCannotRedirect() throws {
        let fixture = try Fixture()
        try fixture.box.file("project/tree/sub/trigger")
        try fixture.box.file("outside/tree/sub/trigger", "kept")
        try fixture.box.file("outside/tree/other", "kept")
        let (identity, _) = try fixture.snapshot("project/tree")
        let (project, moved, outside) = (fixture.path("project"), fixture.path("moved"), fixture.path("outside"))

        let remover = Remover(trash: noTrash) { name in
            guard name == "trigger" else { return }
            #expect(rename(project, moved) == 0)
            #expect(symlink(outside, project) == 0)
        }
        try remover.delete(fixture.path("project/tree"), expecting: identity)

        #expect(!fixture.exists("moved/tree"))
        #expect(try fixture.contents("outside/tree/sub/trigger") == "kept")
        #expect(try fixture.contents("outside/tree/other") == "kept")
    }

    @Test func folderSwappedForALinkIsOnlyUnlinked() throws {
        let fixture = try Fixture()
        try fixture.box.file("tree/a-trigger")
        try fixture.box.file("tree/sub/file")
        try fixture.box.file("outside/file", "kept")
        let (identity, _) = try fixture.snapshot()
        let (sub, moved, outside) = (fixture.path("tree/sub"), fixture.path("moved"), fixture.path("outside"))

        let remover = Remover(trash: noTrash) { name in
            guard name == "a-trigger" else { return }
            #expect(rename(sub, moved) == 0)
            #expect(symlink(outside, sub) == 0)
        }
        try remover.delete(fixture.path("tree"), expecting: identity)

        #expect(!fixture.exists("tree"))
        #expect(fixture.exists("moved/file"))
        #expect(try fixture.contents("outside/file") == "kept")
    }

    /// The walk must not go up into wherever the folder it was in ended up.
    @Test func folderMovedAwayWhileBeingEmptiedStops() throws {
        let fixture = try Fixture()
        try fixture.box.file("tree/sub/a-trigger")
        try fixture.box.file("tree/z-later", "kept")
        try fixture.box.file("outside/z-later", "kept")
        try fixture.box.file("outside/neighbour", "kept")
        let (identity, _) = try fixture.snapshot()
        let (sub, moved) = (fixture.path("tree/sub"), fixture.path("outside/sub"))

        let remover = Remover(trash: noTrash) { name in
            if name == "a-trigger" { #expect(rename(sub, moved) == 0) }
        }
        #expect {
            try remover.delete(fixture.path("tree"), expecting: identity)
        } throws: { isPartialFailure($0, partial: true) }

        #expect(try fixture.contents("tree/z-later") == "kept")
        #expect(try fixture.contents("outside/z-later") == "kept")
        #expect(try fixture.contents("outside/neighbour") == "kept")
    }

    @Test func contentAddedDuringRemovalStays() throws {
        let fixture = try Fixture()
        try fixture.box.file("tree/sub/a-trigger")
        let (identity, _) = try fixture.snapshot()
        let added = fixture.box.path("tree/sub/new")

        let remover = Remover(trash: noTrash) { name in
            if name == "a-trigger" { #expect(throws: Never.self) { try Data("kept".utf8).write(to: added) } }
        }
        #expect {
            try remover.delete(fixture.path("tree"), expecting: identity)
        } throws: { isPartialFailure($0, partial: true) }

        #expect(try fixture.contents("tree/sub/new") == "kept")
    }
}

/// Attaches a small disk image at `mountPoint`. `false` where that is not allowed.
private func attachImage(_ image: String, at mountPoint: String) throws -> Bool {
    let attached = try hdiutil("create", "-size", "4m", "-fs", "HFS+", "-volname", "faxina-test", image)
        && hdiutil("attach", image, "-mountpoint", mountPoint, "-nobrowse")
    if !attached { print("faxina: imagem de disco indisponível, teste de volume montado não executado") }
    return attached
}

@discardableResult
private func hdiutil(_ arguments: String...) throws -> Bool {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    return process.terminationStatus == 0
}

@Suite(.serialized) struct RemoverVolumeTests {
    @Test func refusesAVolumeMountedInside() throws {
        let fixture = try Fixture()
        try fixture.box.file("tree/a-file", "kept")
        try fixture.box.directory("tree/deep/er/mnt")
        let mountPoint = fixture.path("tree/deep/er/mnt")
        guard try attachImage(fixture.path("volume.dmg"), at: mountPoint) else { return }
        defer { _ = try? hdiutil("detach", mountPoint, "-force") }
        try fixture.box.file("tree/deep/er/mnt/inside", "kept")
        let (identity, date) = try fixture.snapshot()

        expectRefusal(.mountedVolume(fixture.path("tree")), fixture.path("tree"), identity, date)

        #expect(try fixture.contents("tree/deep/er/mnt/inside") == "kept")
        #expect(try fixture.contents("tree/a-file") == "kept")
    }

    /// Not even opened: it could be a server that does not answer.
    @Test func theDiskMapLeavesOutAVolumeMountedInside() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.folder("home/Docs/mnt")
        try box.file("home/Docs/x.bin", kilobytes: 100)
        let mountPoint = box.path("home/Docs/mnt")
        guard try attachImage(box.path("volume.dmg"), at: mountPoint) else { return }
        defer { _ = try? hdiutil("detach", mountPoint, "-force") }
        try box.file("home/Docs/mnt/inside.bin", kilobytes: 500)

        #expect(AttributeReader.attributes(of: box.path("home/Docs"))?.isMountPoint == false)
        let docs = open(box.path("home/Docs"), O_RDONLY | O_DIRECTORY)
        defer { close(docs) }
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 * 1024, alignment: 8)
        defer { buffer.deallocate() }
        var mounted: [String] = []
        #expect(AttributeReader.forEachEntry(of: docs, buffer: buffer) { if $0.isMountPoint { mounted.append($0.name) } })
        #expect(mounted == ["mnt"])

        let usage = try DiskScanner(
            config: box.config(), home: box.home, applications: URL(fileURLWithPath: box.path("none")), minimumSize: 1
        ).scan()
        #expect(usage.measured == 100 * 1024 && usage.unreadable == 0)
        #expect(!usage.folders.contains { $0.name == "mnt" })
    }

    @Test func refusesAVolumeMountedOnTheFolder() throws {
        let fixture = try Fixture()
        try fixture.box.directory("tree")
        let mountPoint = fixture.path("tree")
        guard try attachImage(fixture.path("volume.dmg"), at: mountPoint) else { return }
        defer { _ = try? hdiutil("detach", mountPoint, "-force") }
        try fixture.box.file("tree/inside", "kept")
        let (identity, date) = try fixture.snapshot()

        expectRefusal(.mountedVolume(fixture.path("tree")), fixture.path("tree"), identity, date)

        #expect(try fixture.contents("tree/inside") == "kept")
    }

    @Test func volumeMountedDuringRemovalIsNotEntered() throws {
        let fixture = try Fixture()
        try fixture.box.file("tree/a-trigger")
        try fixture.box.directory("tree/z/mnt")
        let mountPoint = fixture.path("tree/z/mnt")
        let image = fixture.path("volume.dmg")
        let probe = fixture.path("probe")
        try fixture.box.directory("probe")
        guard try attachImage(fixture.path("probe.dmg"), at: probe) else { return }
        try hdiutil("detach", probe, "-force")
        defer { _ = try? hdiutil("detach", mountPoint, "-force") }
        let (identity, _) = try fixture.snapshot()

        let remover = Remover(trash: noTrash) { name in
            guard name == "a-trigger" else { return }
            #expect(throws: Never.self) {
                try #require(try attachImage(image, at: mountPoint))
                try Data("kept".utf8).write(to: URL(fileURLWithPath: mountPoint + "/inside"))
            }
        }
        #expect(
            throws: RemoverError.failed(
                path: fixture.path("tree"), detail: "há um volume montado dentro", partial: true)
        ) {
            try remover.delete(fixture.path("tree"), expecting: identity)
        }

        #expect(try fixture.contents("tree/z/mnt/inside") == "kept")
    }
}
