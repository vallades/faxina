import Foundation
import Testing

@testable import FaxinaCore

/// A process started by a test and always stopped by it.
private final class Child {
    private let process = Process()
    var pid: Int32 { process.processIdentifier }

    init(_ executable: String, _ arguments: [String], in directory: String = "/") throws {
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: directory)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    static func reading(_ file: String) throws -> Child {
        try Child("/usr/bin/tail", ["-f", file])
    }

    static func working(in directory: String) throws -> Child {
        try Child("/bin/sleep", ["60"], in: directory)
    }

    func wait() {
        process.waitUntilExit()
    }

    func stop() {
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
    }

    /// A snapshot taken once the child shows up as a user of `folder`: it needs
    /// a moment to open its files, or to get where `ready` expects it. Gives the
    /// last one after ten seconds.
    func snapshot(
        using folder: String, ready: (OpenProcess) -> Bool = { _ in true }
    ) throws -> (InUseSnapshot, OpenProcess?) {
        let deadline = Date().addingTimeInterval(10)
        while true {
            let snapshot = try InUseGuard().snapshot()
            let found = snapshot.users(of: folder, project: folder).first { $0.pid == pid }
            if found.map(ready) == true || Date() > deadline { return (snapshot, found) }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }
}

extension SafetySandbox {
    /// Physical path, as callers of the guard pass it.
    fileprivate func physical(_ relative: String) throws -> String {
        try #require(SafetyFS.realPath(path(relative).path))
    }
}

private func pids(_ snapshot: InUseSnapshot, _ folder: String, _ project: String) -> [Int32] {
    snapshot.users(of: folder, project: project).map(\.pid)
}

@Suite struct InUseGuardProcessTests {
    @Test func openFileInTheFolder() throws {
        let sandbox = try SafetySandbox()
        try sandbox.file("project/node_modules/pkg/deep/index.js")
        let folder = try sandbox.physical("project/node_modules")
        let project = try sandbox.physical("project")
        let child = try Child.reading(folder + "/pkg/deep/index.js")
        defer { child.stop() }

        let (snapshot, found) = try child.snapshot(using: folder)
        #expect(found?.command == "tail")
        #expect(found?.path.hasSuffix("/node_modules/pkg/deep/index.js") == true)
        #expect(pids(snapshot, folder, project).contains(child.pid))
    }

    @Test(arguments: ["project/node_modules", "project/node_modules/pkg"])
    func workingDirectoryInTheFolder(directory: String) throws {
        let sandbox = try SafetySandbox()
        try sandbox.directory(directory)
        let folder = try sandbox.physical("project/node_modules")
        let child = try Child.working(in: try sandbox.physical(directory))
        defer { child.stop() }

        let (_, found) = try child.snapshot(using: folder)
        #expect(found?.command == "sleep")
    }

    @Test(arguments: ["project", "project/src"])
    func workingDirectoryInTheProjectOnly(directory: String) throws {
        let sandbox = try SafetySandbox()
        try sandbox.directory("project/node_modules")
        try sandbox.directory(directory)
        let folder = try sandbox.physical("project/node_modules")
        let project = try sandbox.physical("project")
        let child = try Child.working(in: try sandbox.physical(directory))
        defer { child.stop() }

        let (snapshot, _) = try child.snapshot(using: project)
        #expect(pids(snapshot, folder, project).contains(child.pid))
        #expect(!pids(snapshot, folder, folder).contains(child.pid))
    }

    @Test func openFileInTheProjectButOutsideTheFolderDoesNotCount() throws {
        let sandbox = try SafetySandbox()
        try sandbox.directory("project/node_modules")
        try sandbox.file("project/server.log")
        let folder = try sandbox.physical("project/node_modules")
        let project = try sandbox.physical("project")
        let child = try Child.reading(project + "/server.log")
        defer { child.stop() }

        let (snapshot, found) = try child.snapshot(using: project)
        #expect(found != nil)
        #expect(!pids(snapshot, folder, project).contains(child.pid))
    }

    @Test func unrelatedFoldersAndNamesWithACommonPrefixDoNotCount() throws {
        let sandbox = try SafetySandbox()
        try sandbox.directory("project/node_modules")
        try sandbox.directory("other/node_modules")
        try sandbox.file("project/node_modules-old/a")
        try sandbox.file("project/node_modules (copy)/a")
        try sandbox.directory("project-old")
        let folder = try sandbox.physical("project/node_modules")
        let project = try sandbox.physical("project")
        let other = try sandbox.physical("other")
        let prefixed = try Child.reading(project + "/node_modules-old/a")
        defer { prefixed.stop() }
        let copy = try Child.reading(project + "/node_modules (copy)/a")
        defer { copy.stop() }
        let elsewhere = try Child.working(in: try sandbox.physical("project-old"))
        defer { elsewhere.stop() }

        _ = try prefixed.snapshot(using: project)
        _ = try copy.snapshot(using: project)
        let (snapshot, found) = try elsewhere.snapshot(using: try sandbox.physical("project-old"))
        #expect(found != nil)
        #expect(snapshot.users(of: folder, project: project).isEmpty)
        #expect(snapshot.users(of: other + "/node_modules", project: other).isEmpty)
    }

    @Test(arguments: [
        "ação", "com espaço", "Área de Trabalho", "emoji-\u{1F600}", "back\\slash", "literal\\x41",
        "care^t", "tab\there", "line\nbreak", "control\u{1}\u{1F}\u{7F}", "a (deleted)", "nb\u{A0}sp",
    ])
    func unusualNames(name: String) throws {
        let sandbox = try SafetySandbox()
        try sandbox.file("\(name)/node_modules/\(name)")
        let project = try sandbox.physical(name)
        let folder = project + "/node_modules"
        let reader = try Child.reading(folder + "/" + name)
        defer { reader.stop() }
        let server = try Child.working(in: project)
        defer { server.stop() }

        #expect(try reader.snapshot(using: folder).1 != nil)
        let (snapshot, found) = try server.snapshot(using: project)
        #expect(found != nil)
        // Also when the caller spells it in another case and normalization.
        let spelled = (project.uppercased().decomposedStringWithCanonicalMapping)
        #expect(Set(pids(snapshot, spelled + "/NODE_MODULES", spelled)).isSuperset(of: [reader.pid, server.pid]))
    }

    @Test func symbolicLinks() throws {
        let sandbox = try SafetySandbox()
        try sandbox.file("real/node_modules/a")
        try sandbox.link("alias", to: sandbox.path("real"))
        let folder = try sandbox.physical("real/node_modules")
        let project = try sandbox.physical("real")
        let alias = sandbox.path("alias").path
        let reader = try Child.reading(alias + "/node_modules/a")
        defer { reader.stop() }
        let server = try Child.working(in: alias)
        defer { server.stop() }

        #expect(try reader.snapshot(using: folder).1 != nil)
        let (snapshot, found) = try server.snapshot(using: project)
        #expect(found != nil)
        #expect(Set(pids(snapshot, folder, project)).isSuperset(of: [reader.pid, server.pid]))
        #expect(pids(snapshot, alias + "/node_modules", alias).contains(reader.pid))
    }

    @Test func runningExecutable() throws {
        let sandbox = try SafetySandbox()
        try sandbox.directory("project/node_modules/.bin")
        let folder = try sandbox.physical("project/node_modules")
        let tool = folder + "/.bin/tool"
        try FileManager.default.copyItem(atPath: "/bin/sleep", toPath: tool)
        // A copy of a system binary only runs with a signature of its own.
        try Child("/usr/bin/codesign", ["--force", "--sign", "-", tool]).wait()
        let child = try Child(tool, ["60"])
        defer { child.stop() }

        let (_, found) = try child.snapshot(using: folder)
        #expect(found?.path.hasSuffix("/.bin/tool") == true)
    }

    @Test func theCallingProcessIsLeftOut() throws {
        let sandbox = try SafetySandbox()
        let file = try sandbox.file("project/node_modules/a")
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }

        let folder = try sandbox.physical("project/node_modules")
        let snapshot = try InUseGuard().snapshot()
        #expect(snapshot.users(of: folder, project: folder).isEmpty)
    }
}

// MARK: - A stand-in for lsof

/// A name as lsof writes it in the C locale.
private func escaped(_ name: String) -> String {
    name.utf8.map { byte in
        if byte == UInt8(ascii: "\\") { return "\\\\" }
        if byte < 0x20 || byte >= 0x7F { return String(format: "\\x%02x", byte) }
        return String(UnicodeScalar(byte))
    }.joined()
}

private func record(_ descriptor: String, _ name: String, identity: String = "") -> String {
    "f\(descriptor)\0\(identity)n\(name)\0\n"
}

private func process(_ pid: Int32, _ command: String, _ records: String) -> String {
    "p\(pid)\0c\(command)\0\n" + records
}

private func caller() -> String {
    process(getpid(), "test", record("cwd", escaped(FileManager.default.currentDirectoryPath)))
}

private func identity(of path: String) throws -> String {
    var info = stat()
    try #require(lstat(path, &info) == 0)
    return "D0x\(String(UInt32(truncatingIfNeeded: info.st_dev), radix: 16))\0i\(info.st_ino)\0"
}

@Suite struct InUseGuardOutputTests {
    /// Runs the guard against a script; `$LISTING` holds `listing`.
    private func snapshot(
        _ listing: String = "", script: String = "exec /bin/cat \"$LISTING\"", timeout: TimeInterval = 30
    ) throws -> InUseSnapshot {
        let sandbox = try SafetySandbox()
        let data = try sandbox.file("listing", listing)
        let tool = try sandbox.file("lsof", "#!/bin/sh\nLISTING='\(data.path)'\n\(script)\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        return try InUseGuard(executableURL: tool, timeout: timeout).snapshot()
    }

    @Test func readsAListing() throws {
        let listing = caller()
            + process(1001, "node\\x20js", record("txt", "/nowhere/ab/node_modules/x.node"))
            + process(1002, "nfs", record("cwd", "/nowhere/cd (server:/export/cd)"))
            + process(1003, "gone", record("3", "/nowhere/ef/a (deleted)"))
            + process(1004, "other", record("cwd", "/nowhere/gh (copy)") + record("4", "->0x1f"))
        let snapshot = try snapshot(listing)

        #expect(snapshot.users(of: "/nowhere/ab/node_modules", project: "/nowhere/ab")
            == [OpenProcess(pid: 1001, command: "node js", path: "/nowhere/ab/node_modules/x.node")])
        #expect(pids(snapshot, "/nowhere/cd/node_modules", "/nowhere/cd") == [1002])
        #expect(pids(snapshot, "/nowhere/ef/a", "/nowhere/ef/a") == [1003])
        #expect(pids(snapshot, "/nowhere/gh", "/nowhere/gh").isEmpty)
    }

    /// A file whose physical path is over 760 bytes.
    private func longFile(_ sandbox: SafetySandbox) throws -> String {
        let segment = String(repeating: "s", count: 200)
        let target = try sandbox.file(Array(repeating: segment, count: 4).joined(separator: "/"))
        let path = try #require(SafetyFS.realPath(target.path))
        try #require(path.utf8.count >= 760)
        return path
    }

    /// The kernel cuts the start off paths over 1023 bytes, so a long name may
    /// be whole, cut or gone.
    @Test func longNamesAreCheckedByIdentity() throws {
        let sandbox = try SafetySandbox()
        let path = try longFile(sandbox)
        let identity = try identity(of: path)
        let cut = String(path.drop(while: { $0 == "/" }).drop(while: { $0 != "/" }))
        let tail = "/" + String(repeating: "s/", count: 450) + "f"

        for name in [path, cut.utf8.count >= 760 ? cut : tail, tail] {
            let listing = caller() + process(1001, "long", record("3", name, identity: identity))
            let found = try snapshot(listing).users(of: path, project: path)
            #expect(found == [OpenProcess(pid: 1001, command: "long", path: path)])
        }
    }

    @Test func aLongNameOfADeletedFileIsIgnored() throws {
        let sandbox = try SafetySandbox()
        let path = try longFile(sandbox)
        let identity = try identity(of: path)
        try FileManager.default.removeItem(atPath: path)

        let listing = caller() + process(1001, "long", record("3", path, identity: identity))
        #expect(try snapshot(listing).users(of: "/", project: "/").map(\.pid) == [])
    }

    /// Without identity, or on a volume that does not answer.
    @Test(arguments: ["", "D0x1\0i2\0"])
    func aLongNameThatCannotBeCheckedFails(identity: String) throws {
        let cut = "/" + String(repeating: "s/", count: 450) + "f"
        let listing = caller() + process(1001, "long", record("3", cut, identity: identity))
        let error = #expect(throws: InUseError.self) { try snapshot(listing) }
        #expect(error?.message.contains("pid 1001") == true)
    }

    /// Against the real lsof, which only shows the end of such a path.
    @Test func aLongNameIsResolvedByTheKernel() throws {
        let sandbox = try SafetySandbox()
        try sandbox.directory("project/node_modules")
        let folder = try #require(SafetyFS.realPath(sandbox.path("project/node_modules").path))
        let segment = String(repeating: "s", count: 200)
        let six = "for i in 1 2 3 4 5 6; do"
        // Too long to hand over as one path, so a shell walks down and back up,
        // removing only the empty folders it made.
        func shell(_ script: String) throws -> Child {
            try Child("/bin/sh", ["-c", script], in: folder)
        }
        let make = try shell("\(six) mkdir \(segment) && cd -P \(segment) || exit 1; done")
        make.wait()
        defer {
            let down = "\(six) cd -P \(segment) || exit 1; done"
            try? shell("\(down); \(six) cd -P .. && rmdir \(segment) || exit 1; done").wait()
        }
        let child = try shell("\(six) cd -P \(segment) || exit 1; done; exec /bin/sleep 60")
        defer { child.stop() }

        // The shell shows up in `folder` before it has walked all the way down.
        let deepest = folder + String(repeating: "/" + segment, count: 6)
        let found = try child.snapshot(using: folder) { $0.path == deepest }.1
        #expect(found?.path == deepest)
    }

    /// What is left of a path cut short may still lead to the file through a
    /// link, as `/var/…` does for `/private/var/…`.
    @Test func aNameThatReachesTheFileByAnotherRouteStillCounts() throws {
        let sandbox = try SafetySandbox()
        let path = try longFile(sandbox)
        let root = try #require(SafetyFS.realPath(sandbox.url.path))
        let alias = try sandbox.link("alias", to: URL(fileURLWithPath: root))
        let name = root + "/alias" + String(path.dropFirst(root.count))
        #expect(FileManager.default.fileExists(atPath: alias.path))

        let listing = caller() + process(1001, "long", record("3", name, identity: try identity(of: path)))
        let found = try snapshot(listing).users(of: path, project: path)

        #expect(found == [OpenProcess(pid: 1001, command: "long", path: path)])
    }

    @Test(arguments: [
        "",
        "not lsof output",
        "p1\0\n",
        "p1\0cx\0\nfcwd\0n/\0\n",
        "x1\0\n",
        "n/\0\n",
    ])
    func unbelievableListings(listing: String) throws {
        #expect(throws: InUseError.self) { try snapshot(listing) }
    }

    @Test func damagedListings() throws {
        // Cut short, a bad escape, an unknown field.
        #expect(throws: InUseError.self) { try snapshot(String(caller().dropLast(3))) }
        #expect(throws: InUseError.self) {
            try snapshot(caller() + process(1001, "x", record("3", "/a\\q")))
        }
        #expect(throws: InUseError.self) { try snapshot(caller() + "z\0\n") }
    }

    @Test func theCallerMustBeListedWhereItIs() throws {
        let other = process(1001, "x", record("cwd", "/"))
        #expect(throws: InUseError.self) { try snapshot(other) }
        let misplaced = process(getpid(), "test", record("cwd", "/nowhere"))
        #expect(throws: InUseError.self) { try snapshot(misplaced) }
    }

    @Test func exitStatusAndWarnings() throws {
        #expect(throws: Never.self) { try snapshot(caller(), script: "/bin/cat \"$LISTING\"; exit 1") }
        #expect(throws: InUseError.self) { try snapshot(caller(), script: "/bin/cat \"$LISTING\"; exit 2") }
        #expect(throws: InUseError.self) {
            try snapshot(caller(), script: "/bin/cat \"$LISTING\"; echo oops >&2")
        }
        #expect(throws: InUseError.self) { try snapshot(caller(), script: "/bin/cat \"$LISTING\"; kill -9 $$") }
    }

    @Test func timeout() throws {
        let error = #expect(throws: InUseError.self) {
            try snapshot(script: "exec /bin/sleep 30", timeout: 1)
        }
        #expect(error == InUseError("o lsof não respondeu em 1s"))
    }

    @Test(arguments: ["/nowhere/lsof", "/usr/bin/false", "/usr/bin/true", "/bin/echo"])
    func brokenOrMissingExecutable(path: String) {
        #expect(throws: InUseError.self) {
            try InUseGuard(executableURL: URL(fileURLWithPath: path)).snapshot()
        }
    }
}
