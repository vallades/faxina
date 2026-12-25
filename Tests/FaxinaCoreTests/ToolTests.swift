import Darwin
import Foundation
import Testing

@testable import FaxinaCore

/// Stand-ins for the real tools: they write down how they were called and only touch the
/// home folder of the test. No real cleaning command runs here, except Git LFS in a
/// repository made for it.
private enum Fake {
    static let header = "#!/bin/sh\nD=$(cd \"$(dirname \"$0\")\" && pwd)\necho \"$(basename \"$0\") $*\" >> \"$D/calls\"\nenv > \"$D/env\"\n"
    static let npm = header + """
        case "$*" in
        "config get cache") echo "$HOME/.npm" ;;
        "cache clean --force") rm -rf "${HOME:?}/.npm/_cacache" ;;
        *) exit 64 ;;
        esac
        """
    static let pnpm = header + """
        case "$*" in
        "store path") echo "$HOME/Library/pnpm/store/v11" ;;
        "store prune") rm -f "${HOME:?}/Library/pnpm/store/v11/unused" ;;
        *) exit 64 ;;
        esac
        """
    static let uv = header + """
        case "$*" in
        "cache dir") echo "$HOME/.cache/uv" ;;
        "cache prune") rm -f "${HOME:?}/.cache/uv/unused"; exit 3 ;;
        *) exit 64 ;;
        esac
        """
    static let brew = header + """
        P=$(dirname "$D")
        case "$*" in
        "--prefix") echo "$P" ;;
        "cleanup --dry-run")
          echo "==> Something"
          for f in "$P/Cellar/tool/1.0" "$HOME/Library/Caches/Homebrew/old.tar.gz"; do
            [ -e "$f" ] && echo "Would remove: $f (3 files, 2MB)"
          done
          cat "$D/extra" 2>/dev/null
          echo "==> This operation would free approximately 2MB of disk space." ;;
        "cleanup") rm -rf "$P/Cellar/tool/1.0" "${HOME:?}/Library/Caches/Homebrew/old.tar.gz" ;;
        *) exit 64 ;;
        esac
        """
}

extension FileSandbox {
    fileprivate func program(_ relative: String, _ script: String) throws {
        try folder((relative as NSString).deletingLastPathComponent)
        try script.write(toFile: path(relative), atomically: true, encoding: .utf8)
        try #require(chmod(path(relative), 0o755) == 0)
    }

    fileprivate func tools(_ names: Set<String> = ["npm", "pnpm", "uv", "brew"]) throws {
        try file("home/.npm/_cacache/data", kilobytes: 2000)
        try file("home/.npm/keep", kilobytes: 10)
        try file("home/Library/pnpm/store/v11/unused", kilobytes: 1500)
        try file("home/Library/pnpm/store/v11/used", kilobytes: 1500)
        try file("home/.cache/uv/unused", kilobytes: 1200)
        try file("prefix/Cellar/tool/1.0/bin", kilobytes: 1800)
        try file("prefix/Cellar/tool/2.0/bin", kilobytes: 1800)
        try file("home/Library/Caches/Homebrew/old.tar.gz", kilobytes: 1200)
        for (name, script) in ["npm": Fake.npm, "pnpm": Fake.pnpm, "uv": Fake.uv, "brew": Fake.brew]
        where names.contains(name) {
            try program("prefix/bin/" + name, script)
        }
    }

    fileprivate func toolScanner(protected: [String] = [], roots: [String] = [], timeout: TimeInterval = 30) -> ToolScanner {
        var config = config([], protected: protected)
        config.roots = roots.map(path)
        var runner = ToolRunner(home: home, folders: [path("prefix/bin")])
        runner.commandTimeout = timeout
        return ToolScanner(config: config, home: home, runner: runner)
    }

    fileprivate func toolCleaner(
        _ scanner: ToolScanner? = nil, history: HistoryStore? = nil, willRun: @escaping @Sendable () -> Void = {}
    ) -> ToolCleaner {
        ToolCleaner(
            config: config([]), scanner: scanner ?? toolScanner(), history: history ?? self.history, willRun: willRun)
    }

    fileprivate var calls: [String] {
        ((try? String(contentsOfFile: path("prefix/bin/calls"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }
}

@Suite struct ToolRunnerTests {
    @Test func aProgramThatOthersCanChangeIsNotUsed() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.program("prefix/bin/npm", Fake.npm)
        let runner = ToolRunner(home: box.home, folders: [box.path("nothing"), box.path("prefix/bin")])
        #expect(try runner.program("npm") == box.path("prefix/bin/npm"))
        #expect(try runner.program("uv") == nil)

        for item in ["prefix/bin/npm", "prefix/bin", "prefix"] {
            try #require(chmod(box.path(item), 0o757) == 0)
            #expect(throws: ToolError.self, "\(item)") { try runner.program("npm") }
            try #require(chmod(box.path(item), 0o775) == 0)
            var info = stat()
            try #require(stat(box.path(item), &info) == 0)
            // Writable by the group: only the administrators may be one.
            #expect((ToolRunner.changeableByOthers(box.path("prefix/bin/npm")) == nil) == [0, 80].contains(info.st_gid))
            try #require(chmod(box.path(item), 0o755) == 0)
        }
    }

    @Test func whereALinkLeadsCountsToo() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.program("elsewhere/deep/npm", Fake.npm)
        try box.folder("prefix/bin")
        try FileManager.default.createSymbolicLink(
            atPath: box.path("prefix/bin/npm"), withDestinationPath: "../../elsewhere/deep/npm")
        let runner = ToolRunner(home: box.home, folders: [box.path("prefix/bin")])
        #expect(try runner.program("npm") != nil)
        try #require(chmod(box.path("elsewhere/deep"), 0o777) == 0)
        #expect(throws: ToolError.self) { try runner.program("npm") }
        // A link that goes round never ends.
        try FileManager.default.createSymbolicLink(atPath: box.path("a"), withDestinationPath: "b")
        try FileManager.default.createSymbolicLink(atPath: box.path("b"), withDestinationPath: "a")
        #expect(ToolRunner.changeableByOthers(box.path("a")) != nil)
    }

    @Test func aCommandThatTakesTooLongIsAskedToEnd() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.program("bin/slow", "#!/bin/sh\ntrap 'echo bye > \"$HOME/bye\"; exit 1' TERM\nwhile :; do sleep 0.1; done\n")
        var runner = ToolRunner(home: box.home, folders: [])
        runner.commandTimeout = 4
        #expect(throws: ToolError("o slow não terminou em 4 s e foi interrompido")) {
            try runner.run(box.path("bin/slow"), [], in: box.home.path, limit: .command)
        }
        #expect(box.exists("home/bye"))
    }
}

@Suite struct ToolScannerTests {
    @Test func asksAndSimulatesWithoutCleaning() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.tools()

        let result = try box.toolScanner().scan()

        #expect(result.skipped.isEmpty)
        #expect(result.items.map(\.tool) == [.homebrew, .npm, .pnpm, .uv])
        #expect(box.calls == [
            "brew --prefix", "brew cleanup --dry-run", "npm config get cache", "pnpm store path", "uv cache dir",
        ])
        let brew = try #require(result.items.first)
        #expect(brew.oldVersions == [box.path("prefix/Cellar/tool/1.0")] && brew.removals.count == 2)
        #expect(brew.size == Int64(3000 * 1024))
        #expect(result.items[1].size == Int64(2000 * 1024) && result.items[1].folder == box.path("home/.npm/_cacache"))
        // How much of it goes is only known afterwards.
        #expect(result.items[2].size == nil && result.items[2].folderSize == Int64(3000 * 1024))
        #expect(result.items[1].command == box.path("prefix/bin/npm") + " cache clean --force")
    }

    @Test func theEnvironmentIsMadeFromNothing() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.tools(["brew"])
        setenv("FAXINA_TEST_LEAK", "1", 1)
        defer { unsetenv("FAXINA_TEST_LEAK") }
        _ = try box.toolScanner().scan()
        let environment = try String(contentsOfFile: box.path("prefix/bin/env"), encoding: .utf8)
        #expect(!environment.contains("FAXINA_TEST_LEAK"))
        // Without this one, Homebrew also uninstalls programs.
        for line in [
            "HOMEBREW_NO_AUTOREMOVE=1", "HOMEBREW_NO_AUTO_UPDATE=1", "https_proxy=http://127.0.0.1:9",
            "HOME=" + box.home.path,
        ] { #expect(environment.split(separator: "\n").contains(Substring(line)), "\(line)") }
    }

    /// npm and pnpm create their folder when asked where it is.
    @Test func aToolNeverUsedIsNotAsked() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        for (name, script) in ["npm": Fake.npm, "pnpm": Fake.pnpm, "uv": Fake.uv] {
            try box.program("prefix/bin/" + name, script)
        }
        #expect(try box.toolScanner().scan() == ToolScanResult())
        #expect(box.calls.isEmpty)
    }

    @Test(arguments: ["home/.npm", "home/.npm/_cacache/data", "home"])
    func nothingProtectedIsCleaned(_ protected: String) throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.tools(["npm"])
        let result = try box.toolScanner(protected: [protected]).scan()
        #expect(result.items.isEmpty && result.skipped.map(\.reason) == ["pasta protegida"])
    }

    @Test func aProtectedOldVersionStopsHomebrew() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.tools(["brew"])
        for protected in ["prefix/Cellar/tool/1.0", "prefix/Cellar", "prefix/Cellar/tool/1.0/bin"] {
            #expect(try box.toolScanner(protected: [protected]).scan().items.isEmpty, "\(protected)")
        }
    }

    @Test func aLinkOrAnotherPlaceIsLeftOut() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.tools(["npm"])
        try FileManager.default.moveItem(atPath: box.path("home/.npm"), toPath: box.path("outside"))
        try FileManager.default.createSymbolicLink(atPath: box.path("home/.npm"), withDestinationPath: box.path("outside"))
        #expect(try box.toolScanner().scan().skipped.map(\.reason) == ["o caminho passa por um link"])

        try FileManager.default.removeItem(atPath: box.path("home/.npm"))
        try box.folder("home/.npm")
        try box.program("prefix/bin/npm", "#!/bin/sh\necho '\(box.path("outside"))'\n")
        #expect(try box.toolScanner().scan().items.isEmpty)
        for answer in ["echo relative", "echo /a; echo /b", "exit 1", "true"] {
            try box.program("prefix/bin/npm", "#!/bin/sh\n\(answer)\n")
            let result = try box.toolScanner().scan()
            #expect(result.items.isEmpty && result.skipped.count == 1, "\(answer)")
        }
    }

    @Test(arguments: [
        "==> Would autoremove 2 unneeded formulae:", "Would remove: relative (1KB)", "Would uninstall: /opt/x (1KB)",
        "Would remove: /etc/hosts (1KB)", "Would remove: PREFIX/../home/Docs (1KB)", "Would remove: PREFIX (1KB)",
    ])
    func whatHomebrewWouldDoMustBeUnderstood(_ line: String) throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.tools(["brew"])
        try line.replacingOccurrences(of: "PREFIX", with: box.path("prefix"))
            .write(toFile: box.path("prefix/bin/extra"), atomically: true, encoding: .utf8)
        let result = try box.toolScanner().scan()
        #expect(result.items.isEmpty && result.skipped.count == 1)
    }

    @Test func readsEveryLineOfTheSimulation() throws {
        let found = try ToolScanner.removals("""
            Warning: Skipping a: most recent version 2 not installed
            Would remove: /p/Cellar/a (b)/1.0 (12 files, 3.4MB)
            Would remove (broken link): /p/bin/a (x)
            Would remove (empty directory): /p/share/a
            Would prune 3 files from: /p/cache
            ==> This operation would free approximately 3.4MB of disk space.
            """)
        #expect(found.map(\.path) == ["/p/Cellar/a (b)/1.0", "/p/bin/a (x)", "/p/share/a", "/p/cache"])
        #expect(found.map(\.whole) == [true, true, true, false])
    }
}

@Suite struct ToolCleanerTests {
    @Test func runsEachConfirmedCommandAndMeasures() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.tools()
        let items = try box.toolScanner().scan().items
        let cleaner = box.toolCleaner()
        let review = try cleaner.review(items)
        #expect(review.items == items && review.refused.isEmpty)
        #expect(try box.history.entries().isEmpty && box.exists("home/.npm/_cacache/data"))

        let results = try cleaner.apply(review)

        #expect(results.map(\.freed) == [3000, 2000, 1500, 1200].map { Int64($0 * 1024) })
        #expect(results.prefix(3).allSatisfy { $0.outcome == .cleaned })
        // uv ended with an error after freeing something.
        guard case .failed = results[3].outcome else {
            Issue.record("\(results[3])")
            return
        }
        for kept in ["home/.npm/keep", "home/Library/pnpm/store/v11/used", "prefix/Cellar/tool/2.0/bin"] {
            #expect(box.exists(kept))
        }
        let entries = HistoryStore.latestPerOperation(try box.history.entries())
        #expect(entries.map(\.outcome) == [.partial, .deleted, .deleted, .deleted])
        #expect(entries.allSatisfy { $0.ranCommand })
        #expect(entries.last?.detail == "Comando: \(items[0].command)" && entries.last?.size == Int64(3000 * 1024))
        #expect(try box.history.entries().count == 8)
    }

    @Test func aNewRemovalSinceTheConfirmationStopsHomebrew() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.tools(["brew"])
        let cleaner = box.toolCleaner()
        let review = try cleaner.review(try box.toolScanner().scan().items)
        try box.file("prefix/Cellar/tool/2.0/bin")
        try "Would remove: \(box.path("prefix/Cellar/tool/2.0")) (1 file, 1KB)"
            .write(toFile: box.path("prefix/bin/extra"), atomically: true, encoding: .utf8)
        let results = try cleaner.apply(review)
        #expect(results.map(\.outcome) == [.refused("Fica como está: mudou desde a conferência.")])
        #expect(box.exists("prefix/Cellar/tool/1.0/bin") && !box.calls.contains("brew cleanup"))
        #expect(try box.history.entries().isEmpty)
    }

    @Test(arguments: [false, true])
    func anotherFolderInThePlaceStopsIt(_ atTheLastInstant: Bool) throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.tools(["npm"])
        let folder = box.path("home/.npm/_cacache")
        let swap: @Sendable () -> Void = {
            try? FileManager.default.moveItem(atPath: folder, toPath: folder + "-moved")
            try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try? Data(count: 2_000_000).write(to: URL(fileURLWithPath: folder + "/other"))
        }
        let nothing: @Sendable () -> Void = {}
        let cleaner = box.toolCleaner(willRun: atTheLastInstant ? swap : nothing)
        let review = try cleaner.review(try box.toolScanner().scan().items)
        if !atTheLastInstant { swap() }
        let results = try cleaner.apply(review)
        #expect(results.map(\.outcome) == [.refused("Fica como está: mudou desde a conferência.")])
        #expect(box.exists("home/.npm/_cacache/other") && !box.calls.contains("npm cache clean --force"))
        #expect(try box.history.entries().last?.outcome == (atTheLastInstant ? .failed : nil))
    }

    @Test func aFileInUseStopsIt() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.tools(["npm", "brew"])
        let items = try box.toolScanner().scan().items
        let reader = Process()
        reader.executableURL = URL(fileURLWithPath: "/usr/bin/tail")
        reader.arguments = ["-f", box.path("home/.npm/_cacache/data"), box.path("prefix/Cellar/tool/1.0/bin")]
        reader.standardOutput = FileHandle.nullDevice
        try reader.run()
        defer { reader.terminate() }
        usleep(500_000)
        let review = try box.toolCleaner().review(items)
        #expect(review.items.isEmpty && review.refused.count == 2)
        #expect(review.refused.allSatisfy { $0.reason.contains("tail") })
    }

    @Test func onlyWhatWasFoundRunsWhateverTheItemSays() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.tools(["npm"])
        let cleaner = box.toolCleaner()
        var review = try cleaner.review(try box.toolScanner().scan().items)
        try box.program("prefix/bin/other", "#!/bin/sh\ntouch \"$HOME/ran\"\n")
        let good = review.items[0]
        var program = good, arguments = good, directory = good
        program.program = box.path("prefix/bin/other")
        arguments.arguments = ["cache", "clean", "--force", "--cache", "/x"]
        directory.directory = "/"
        review.items = [program, arguments, directory]
        let results = try cleaner.apply(review)
        #expect(results.allSatisfy { if case .refused = $0.outcome { true } else { false } } && results.count == 3)
        #expect(!box.exists("home/ran") && box.exists("home/.npm/_cacache/data"))
    }

    @Test func withoutTheHistoryNothingRuns() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.tools(["npm"])
        try box.folder("history-folder")
        let cleaner = box.toolCleaner(history: HistoryStore(fileURL: URL(fileURLWithPath: box.path("history-folder"))))
        let review = try cleaner.review(try box.toolScanner().scan().items)
        #expect(throws: ToolCleaner.Failure.self) { try cleaner.apply(review) }
        #expect(box.exists("home/.npm/_cacache/data"))
    }

    @Test func stoppingLeavesTheNextOnes() async throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.tools(["npm", "pnpm"])
        let stop: @Sendable () -> Void = { withUnsafeCurrentTask { task in task?.cancel() } }
        let cleaner = box.toolCleaner(willRun: stop)
        let review = try cleaner.review(try box.toolScanner().scan().items)
        let results = try await Task.detached { try cleaner.apply(review) }.value
        // The one that had started ends, and is measured.
        #expect(results.map(\.outcome) == [.cleaned] && results.first?.freed == Int64(2000 * 1024))
        #expect(!box.calls.contains("pnpm store prune"))
    }

    @Test func aCommandThatHangsIsStopped() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.tools(["npm"])
        try box.program(
            "prefix/bin/npm",
            "#!/bin/sh\n[ \"$1\" = config ] && { echo \"$HOME/.npm\"; exit; }\nexec sleep 30\n")
        let cleaner = box.toolCleaner(box.toolScanner(timeout: 1))
        let results = try cleaner.apply(try cleaner.review(try box.toolScanner().scan().items))
        #expect(results.map(\.outcome) == [.failed("Fica como está: o npm não terminou em 1 s e foi interrompido.")])
        #expect(try box.history.entries().last?.outcome == .failed)
    }
}

/// The real Git LFS, in a repository of the test. It is only skipped where it is not installed.
private let lfsProgram = ["/opt/homebrew/bin/git-lfs", "/usr/local/bin/git-lfs"]
    .first { access($0, X_OK) == 0 && ToolRunner.changeableByOthers($0) == nil }

/// A server for Git LFS on this Mac: keeps the files in a folder and says what it lacks.
private final class LFSServer {
    private let process = Process()
    let url: String

    init(folder: String) throws {
        let script = """
            import http.server, json, os, sys
            root = sys.argv[1]
            class Handler(http.server.BaseHTTPRequestHandler):
                def log_message(self, *a): pass
                def reply(self, code, body=b""):
                    self.send_response(code)
                    self.send_header("Content-Type", "application/vnd.git-lfs+json")
                    self.send_header("Content-Length", str(len(body)))
                    self.end_headers()
                    self.wfile.write(body)
                def body(self): return self.rfile.read(int(self.headers.get("Content-Length", 0)))
                def do_PUT(self):
                    data = self.body()
                    with open(os.path.join(root, os.path.basename(self.path)), "wb") as f: f.write(data)
                    self.reply(200)
                def do_POST(self):
                    data = self.body()
                    if not self.path.endswith("/objects/batch"): return self.reply(404, b"{}")
                    if os.path.exists(os.path.join(root, "broken")): return self.reply(403, b"{}")
                    ask, out = json.loads(data), []
                    for o in ask["objects"]:
                        item = {"oid": o["oid"], "size": o["size"]}
                        link = {"href": "http://127.0.0.1:%d/%s" % (self.server.server_port, o["oid"])}
                        if ask["operation"] == "upload": item["actions"] = {"upload": link}
                        elif os.path.exists(os.path.join(root, o["oid"])): item["actions"] = {"download": link}
                        else: item["error"] = {"code": 404, "message": "missing"}
                        out.append(item)
                    self.reply(200, json.dumps({"transfer": "basic", "objects": out}).encode())
            server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
            print(server.server_port, flush=True)
            server.serve_forever()
            """
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-I", "-c", script, folder]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let port = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
        url = "http://127.0.0.1:" + port.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    deinit { process.terminate() }
}

@Suite struct LFSTests {
    private func git(_ box: FileSandbox, _ folder: String, date: String = "2026-01-01T00:00:00Z", _ arguments: String...) throws {
        let result = try ProcessRunner.run(
            executableURL: URL(fileURLWithPath: LFSRepository.git),
            arguments: ["-c", "user.name=t", "-c", "user.email=t@example.invalid"] + arguments,
            environment: [
                "HOME": box.home.path, "PATH": box.path("prefix/bin") + ":/usr/bin:/bin",
                "GIT_AUTHOR_DATE": date, "GIT_COMMITTER_DATE": date,
            ], directory: URL(fileURLWithPath: box.path(folder)), timeout: 30)
        try #require(result.status == 0, "\(arguments) \(String(decoding: result.stderr, as: UTF8.self))")
    }

    /// Two versions of a file, both on the server; only the last one is in use.
    private func repository(_ box: FileSandbox, _ name: String = "home/code/app") throws -> LFSServer {
        try box.folder("server")
        let server = try LFSServer(folder: box.path("server"))
        try box.folder("prefix/bin")
        let link = box.path("prefix/bin/git-lfs")
        if !box.exists("prefix/bin/git-lfs") {
            try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: try #require(lfsProgram))
            try git(box, "home", "lfs", "install", "--skip-repo")
        }
        try box.folder(name)
        try box.folder(name + "-server.git")
        try git(box, name + "-server.git", "init", "-q", "--bare")
        try git(box, name, "init", "-q", "-b", "main")
        try git(box, name, "lfs", "track", "*.bin")
        for version in [UInt8(1), 2] {
            try box.file(name + "/a.bin", kilobytes: 1000 + Int(version), byte: version)
            try git(box, name, "add", "-A")
            try git(box, name, "commit", "-q", "-m", "version")
        }
        try git(box, name, "remote", "add", "origin", "file://" + box.path(name + "-server.git"))
        try git(box, name, "config", "lfs.url", server.url)
        try git(box, name, "push", "-q", "origin", "main")
        return server
    }

    private func objects(_ box: FileSandbox, _ name: String = "home/code/app") -> Int {
        let files = FileManager.default.enumerator(atPath: box.path(name + "/.git/lfs/objects"))?.allObjects as? [String]
        return (files ?? []).count { ($0 as NSString).lastPathComponent.count == 64 }
    }

    @Test(.enabled(if: lfsProgram != nil)) func removesOldFilesThatTheServerHas() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        let server = try repository(box)
        defer { withExtendedLifetime(server) {} }
        let scanner = box.toolScanner(roots: ["home/code"])
        let found = try scanner.scan()
        #expect(found.skipped.isEmpty && objects(box) == 2)
        let item = try #require(found.items.first)
        #expect(item.tool == .gitLFS && item.removals.count == 1 && item.size == Int64(1004 * 1024))
        #expect(item.directory == box.path("home/code/app") && item.server == "127.0.0.1")

        let cleaner = box.toolCleaner(scanner)
        let results = try cleaner.apply(try cleaner.review(found.items))

        #expect(results.map(\.outcome) == [.cleaned] && (results.first?.freed ?? 0) >= Int64(1004 * 1024))
        #expect(objects(box) == 1 && box.exists("home/code/app/a.bin"))
        #expect(try scanner.scan().items.isEmpty)
    }

    /// Git LFS takes any folder for a server that has everything.
    @Test(.enabled(if: lfsProgram != nil)) func aFolderInPlaceOfTheServerIsLeftOut() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        let server = try repository(box)
        try git(box, "home/code/app", "config", "--unset", "lfs.url")
        let result = try box.toolScanner(roots: ["home/code"]).scan()
        #expect(result.items.isEmpty && result.skipped.first?.reason.contains("não consegue conferir") == true)
        withExtendedLifetime(server) {}
    }

    @Test(.enabled(if: lfsProgram != nil), arguments: [false, true])
    func aServerWithoutTheCopyKeepsEverything(_ broken: Bool) throws {
        let box = try FileSandbox()
        defer { box.remove() }
        let server = try repository(box)
        defer { withExtendedLifetime(server) {} }
        let scanner = box.toolScanner(roots: ["home/code"])
        let cleaner = box.toolCleaner(scanner)
        let review = try cleaner.review(try scanner.scan().items)
        #expect(review.items.count == 1)
        if broken {
            try box.file("server/broken", kilobytes: 1)
        } else {
            try FileManager.default.removeItem(atPath: box.path("server/" + review.items[0].removals[0]))
        }
        let results = try cleaner.apply(review)
        guard case .failed = results.first?.outcome else {
            Issue.record("\(results)")
            return
        }
        #expect(objects(box) == 2 && results[0].freed == 0)
        #expect(broken || results[0].outcome == .failed(
            "O servidor não tem uma cópia de todos os arquivos, então o Git LFS não apagou nenhum."))
        withExtendedLifetime(server) {}
    }

    @Test(.enabled(if: lfsProgram != nil)) func leavesOutRepositoriesThatShareOrRunThings() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        let server = try repository(box)
        defer { withExtendedLifetime(server) {} }
        let scanner = box.toolScanner(roots: ["home/code"])
        #expect(try scanner.scan().items.count == 1)
        for (key, value) in [
            ("lfs.storage", box.path("shared")), ("core.sshCommand", "touch x"), ("credential.helper", "!touch x"),
            ("lfs.customtransfer.x.path", "/bin/sh"), ("lfs.pruneremotetocheck", "other"), ("include.path", "../other"),
            ("diff.x.textconv", "touch"), ("filter.lfs.clean", "git-lfs clean; touch x"),
        ] {
            try git(box, "home/code/app", "config", key, value)
            let result = try scanner.scan()
            #expect(result.items.isEmpty && result.skipped.count == 1, "\(key)")
            try git(box, "home/code/app", "config", "--unset", key)
        }
        // From the user's own settings, the folder in use is what tells.
        try git(box, "home", "config", "--global", "lfs.storage", box.path("shared"))
        #expect(try scanner.scan().items.isEmpty)
        try git(box, "home", "config", "--global", "--unset", "lfs.storage")
        // Nor may the user's settings skip the verification.
        for key in ["lfs.standalonetransferagent", "lfs.\(server.url).sshtransfer"] {
            try git(box, "home", "config", "--global", key, "x")
            #expect(try scanner.scan().items.isEmpty, "\(key)")
            try git(box, "home", "config", "--global", "--unset", key)
        }
        #expect(try scanner.scan().items.count == 1)

        #expect(try box.toolScanner(protected: ["home/code/app"], roots: ["home/code"]).scan().items.isEmpty)
        #expect(try box.toolScanner(protected: ["home/code/app/.git/lfs"], roots: ["home/code"]).scan().items.isEmpty)
        try git(box, "home/code/app", "remote", "remove", "origin")
        #expect(try scanner.scan().items.isEmpty)
    }

    @Test(.enabled(if: lfsProgram != nil)) func aGitOperationUnderWayStopsIt() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        let server = try repository(box)
        defer { withExtendedLifetime(server) {} }
        let scanner = box.toolScanner(roots: ["home/code"])
        let items = try scanner.scan().items
        try box.file("home/code/app/.git/index.lock", kilobytes: 1)
        let review = try box.toolCleaner(scanner).review(items)
        #expect(review.items.isEmpty && review.refused.first?.reason.contains("trabalhando") == true)
    }

    @Test func readsTheNameOfTheServerOnly() {
        #expect(LFSRepository.server("https://user:secret@git.example.com/a/b.git/info/lfs (auth=none)") == "git.example.com")
        #expect(LFSRepository.server("ssh://git@git.example.com/a/b") == nil)
        #expect(LFSRepository.server("file:///a/b (auth=none)") == nil)
    }

    @Test func readsTheObjectsOfTheSimulation() {
        let id = String(repeating: "a1", count: 32)
        #expect(LFSRepository.objects("2 local objects, 1 retained, done.\n * \(id) (3.0 MB), done.\n * abc (1 B)\n") == [id])
    }

    @Test(arguments: [
        ("core.sshCommand", "x", true), ("credential.https://example.com.helper", "!x", true), ("alias.lfs", "!x", true),
        ("lfs.extension.x.clean", "x", true), ("filter.other.process", "x", true), ("filter.lfs.clean", "x", true),
        ("filter.lfs.process", "git-lfs filter-process", false), ("filter.lfs.required", "true", false),
        ("remote.origin.url", "https://example.com", false), ("branch.main.remote", "origin", false),
        ("lfs.https://example.com/x.access", "basic", false), ("core.bare", "false", false),
        ("core.hooksPath", ".husky", false), ("remote.origin.uploadpack", "x", true),
    ])
    func knowsWhichSettingsRunPrograms(_ key: String, _ value: String, _ expected: Bool) {
        #expect(LFSRepository.mayRunPrograms(key: key, value: value) == expected)
    }
}
