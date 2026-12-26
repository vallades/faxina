import Foundation
import Testing

@testable import FaxinaCore

/// A disposable tree under the temporary directory. Every file is created long
/// ago unless the test says otherwise.
struct ScanSandbox {
    let root: URL
    let now = Date()

    init() throws {
        let base = TestDirectory.base
            .appendingPathComponent("faxina-scan-\(UUID().uuidString).noindex")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let resolved = realpath(base.path, nil)!
        defer { free(resolved) }
        root = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }

    func path(_ relative: String) -> String {
        relative.isEmpty ? root.path : root.path + "/" + relative
    }

    @discardableResult
    func file(_ relative: String, _ content: String = "x", ageDays: Double = 100.5) throws -> URL {
        let url = URL(fileURLWithPath: path(relative))
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-ageDays * 86_400)], ofItemAtPath: url.path)
        return url
    }

    /// An idle npm project with an installed `node_modules`.
    func npmProject(_ relative: String, lockfile: String? = "package-lock.json") throws {
        let prefix = relative.isEmpty ? "" : relative + "/"
        try file(prefix + "package.json", "{}")
        if let lockfile { try file(prefix + lockfile) }
        try file(prefix + "index.js")
        try file(prefix + "node_modules/dep/index.js", String(repeating: "a", count: 10_000), ageDays: 0)
    }

    func link(_ relative: String, to target: String) throws {
        try FileManager.default.createSymbolicLink(
            atPath: path(relative), withDestinationPath: path(target))
    }

    func git(_ relative: String, _ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", path(relative), "-c", "user.email=t@example.com", "-c", "user.name=t"] + arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
    }

    /// Creating files leaves every folder looking new; a quiet project's are old.
    func ageDirectories(days: Double = 100.5) throws {
        let old: [FileAttributeKey: Any] = [.modificationDate: now.addingTimeInterval(-days * 86_400)]
        let walker = FileManager.default.enumerator(atPath: root.path)
        while let relative = walker?.nextObject() as? String {
            if walker?.fileAttributes?[.type] as? FileAttributeType == .typeDirectory {
                try FileManager.default.setAttributes(old, ofItemAtPath: path(relative))
            }
        }
        try FileManager.default.setAttributes(old, ofItemAtPath: root.path)
    }

    func scan(
        roots: [String] = [""], protected: [String] = [], idleDays: Int = 30,
        rules: [Rule] = ScanSandbox.rules, home: String? = nil
    ) async throws -> Plan {
        let config = Config(
            roots: roots.map { path($0) },
            protectedPaths: protected.map { path($0) },
            idleDays: idleDays,
            rules: rules)
        try ageDirectories()
        let scanner = home.map { DependencyScanner(config: config, home: path($0)) }
            ?? DependencyScanner(config: config)
        return try await scanner.scan(now: now)
    }

    static let rules = [
        Rule(
            id: "node-modules", match: .init(dirName: "node_modules"),
            require: .init(
                siblings: ["package.json"], lockfiles: ["pnpm-lock.yaml", "package-lock.json"]),
            action: .delete, regenerate: "instalar as dependências do projeto"),
        Rule(
            id: "next-build", match: .init(dirName: ".next"),
            require: .init(siblings: ["package.json"]), action: .delete),
        Rule(
            id: "cargo-target", match: .init(dirName: "target"),
            require: .init(siblings: ["Cargo.toml"]), action: .delete, regenerate: "cargo build"),
    ]

    func candidatePaths(_ plan: Plan) -> Set<String> {
        Set(plan.candidates.map(\.path))
    }

    func skipReason(_ plan: Plan, _ relative: String) -> String? {
        plan.skipped.first { $0.path == path(relative) }?.reason
    }
}

@Suite struct ScanTests {
    @Test func aCancelledScanNeverReturnsPartOfAPlan() async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        for index in 0..<5 { try box.npmProject("app\(index)") }
        let config = Config(roots: [box.root.path], protectedPaths: [], idleDays: 0, rules: ScanSandbox.rules)

        // At each message, so that every stage is cut short once.
        for stop in 1...12 {
            let (signals, signal) = AsyncStream<Void>.makeStream()
            let gate = DispatchSemaphore(value: 0)
            let count = Counter()
            let scan = Task {
                try await DependencyScanner(config: config).scan(progress: { _ in
                    guard count.next() == stop else { return }
                    signal.yield()
                    gate.wait()
                })
            }
            for await _ in signals { break }
            scan.cancel()
            gate.signal()
            await #expect(throws: CancellationError.self) { try await scan.value }
        }
    }

    @Test func findsAnIdleProjectWithLockfile() async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try box.npmProject("app")

        let plan = try await box.scan()

        let candidate = try #require(plan.candidates.first)
        #expect(plan.candidates.count == 1)
        #expect(candidate.path == box.path("app/node_modules"))
        #expect(candidate.projectPath == box.path("app"))
        #expect(candidate.ruleID == "node-modules")
        #expect(candidate.action == .delete)
        #expect(candidate.howToRecreate == "instalar as dependências do projeto")
        #expect(candidate.realSize > 0)
        #expect(candidate.apparentSize >= candidate.realSize)
        #expect(candidate.reason.contains("há 100 dias"))
        #expect(plan.roots == [box.path("")])
    }

    @Test func outsideGitIsKeptWithMediumRisk() async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try box.npmProject("app")

        let candidate = try #require(try await box.scan().candidates.first)

        #expect(candidate.risk == .medium)
        #expect(candidate.reason.contains("Git"))
    }

    @Test func withoutLockfileGoesToTrash() async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try box.npmProject("app", lockfile: nil)

        let candidate = try #require(try await box.scan().candidates.first)

        #expect(candidate.action == .trash)
        #expect(candidate.risk == .medium)
        #expect(candidate.reason.contains("lockfile"))
    }

    @Test func rulesWithoutLockfilesKeepTheirAction() async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try box.file("rust/Cargo.toml")
        try box.file("rust/target/debug/app")

        let candidate = try #require(try await box.scan().candidates.first)

        #expect(candidate.action == .delete)
        #expect(candidate.projectPath == box.path("rust"))
    }

    @Test func ignoresFoldersWithoutTheRequiredSibling() async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try box.file("a/target/data.txt")
        try box.file("b/node_modules/dep/index.js")

        let plan = try await box.scan()

        #expect(plan.candidates.isEmpty)
        #expect(plan.skipped.isEmpty)
    }

    @Test func neverDescendsIntoMatchedOrGitFolders() async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try box.npmProject("app")
        try box.file("app/.gitignore", "node_modules\n")
        try box.git("app", "init", "-q")
        try box.npmProject("app/node_modules/nested")
        try box.npmProject("app/.git/hidden")
        // Matched by name only: still not entered.
        try box.npmProject("other/target/inner")

        let plan = try await box.scan()

        #expect(box.candidatePaths(plan) == [box.path("app/node_modules")])
    }

    @Test func neverFollowsSymbolicLinks() async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try box.npmProject("outside/app")
        try box.file("root/linked/package.json")
        try box.file("root/linked/package-lock.json")
        try box.link("root/linked/node_modules", to: "outside/app/node_modules")
        try box.link("root/elsewhere", to: "outside")

        let plan = try await box.scan(roots: ["root"])

        #expect(plan.candidates.isEmpty)
    }

    @Test func activeProjectIsSkipped() async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try box.npmProject("app")
        try box.file("app/src/deep/today.js", ageDays: 1)

        let plan = try await box.scan()

        #expect(plan.candidates.isEmpty)
        #expect(box.skipReason(plan, "app/node_modules")?.contains("ativo") == true)
    }

    @Test func idleDaysIsMeasuredAgainstNow() async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try box.npmProject("app")

        #expect(try await box.scan(idleDays: 99).candidates.count == 1)
        #expect(try await box.scan(idleDays: 101).candidates.isEmpty)
    }

    @Test func generatedFoldersAndFinderFilesDoNotCountAsActivity() async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try box.npmProject("app")
        try box.file("app/.gitignore", "node_modules\n.next\n")
        try box.git("app", "init", "-q")
        try box.file("app/Cargo.toml")
        try box.file("app/.next/cache", ageDays: 0)
        try box.file("app/target/out", ageDays: 0)
        try box.file("app/.git/today", ageDays: 0)
        try box.file("app/.DS_Store", ageDays: 0)

        let plan = try await box.scan()

        #expect(box.candidatePaths(plan).contains(box.path("app/node_modules")))
        #expect(box.candidatePaths(plan).contains(box.path("app/.next")))
    }

    @Test func workspaceLockfileMakesTheMonorepoRootTheProject() async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try box.npmProject("mono", lockfile: "pnpm-lock.yaml")
        try box.file("mono/pnpm-workspace.yaml", "packages:\n  - 'packages/*'\n")
        try box.npmProject("mono/packages/a", lockfile: nil)

        let idle = try await box.scan()
        let package = try #require(
            idle.candidates.first { $0.path == box.path("mono/packages/a/node_modules") })
        #expect(package.action == .delete)
        #expect(package.projectPath == box.path("mono"))

        // Work anywhere in the install unit keeps every part of it.
        try box.file("mono/packages/b/new.js", ageDays: 0)
        #expect(try await box.scan().candidates.isEmpty)
    }

    @Test func lockfileSearchStopsAtTheGitRepository() async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try box.file("group/pnpm-lock.yaml")
        try box.npmProject("group/repo", lockfile: nil)
        try box.file("group/repo/.gitignore", "node_modules\n")
        try box.git("group/repo", "init", "-q")

        let candidate = try #require(try await box.scan().candidates.first)

        #expect(candidate.action == .trash)
        #expect(candidate.projectPath == box.path("group/repo"))
    }

    @Test func lockfileSearchStopsAtTheScanRoot() async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try box.file("pnpm-lock.yaml")
        try box.npmProject("root/app", lockfile: nil)

        let candidate = try #require(try await box.scan(roots: ["root"]).candidates.first)

        #expect(candidate.action == .trash)
    }

    @Test func gitDecidesWhatIsKept() async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try box.npmProject("ignored")
        try box.file("ignored/.gitignore", "node_modules\n")
        try box.git("ignored", "init", "-q")
        try box.npmProject("loose")
        try box.git("loose", "init", "-q")
        try box.npmProject("tracked")
        try box.git("tracked", "init", "-q")
        try box.git("tracked", "add", "-f", "node_modules")

        let plan = try await box.scan()

        #expect(box.candidatePaths(plan) == [box.path("ignored/node_modules")])
        #expect(plan.candidates.first?.risk == .low)
        #expect(box.skipReason(plan, "loose/node_modules") != nil)
        #expect(box.skipReason(plan, "tracked/node_modules") != nil)
    }

    @Test func protectedPathsAreNeverScanned() async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try box.npmProject("keep/app")
        try box.npmProject("free")

        let plan = try await box.scan(protected: ["keep"])

        #expect(box.candidatePaths(plan) == [box.path("free/node_modules")])
        #expect(box.skipReason(plan, "keep")?.contains("protegido") == true)
    }

    @Test func folderHoldingAProtectedPathIsNotACandidate() async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try box.npmProject("app")

        let plan = try await box.scan(protected: ["app/node_modules/dep"])

        #expect(plan.candidates.isEmpty)
        #expect(box.skipReason(plan, "app/node_modules")?.contains("protegido") == true)
    }

    @Test func overlappingRootsDoNotDuplicate() async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try box.npmProject("group/app")

        let plan = try await box.scan(roots: ["group/app", "", "group"])

        #expect(plan.candidates.count == 1)
        #expect(plan.roots == [box.path("")])
    }

    @Test func missingRootIsReported() async throws {
        let box = try ScanSandbox()
        defer { box.remove() }

        let plan = try await box.scan(roots: ["nope"])

        #expect(plan.candidates.isEmpty)
        #expect(box.skipReason(plan, "nope") != nil)
    }

    @Test func candidatesAreSortedBySizeAndIdsAreStable() async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try box.npmProject("small")
        try box.npmProject("big")
        try box.file("big/node_modules/blob", String(repeating: "b", count: 2_000_000))

        let first = try await box.scan()
        let second = try await box.scan()

        #expect(first.candidates.map(\.path) == [box.path("big/node_modules"), box.path("small/node_modules")])
        #expect(first.candidates.map(\.id) == second.candidates.map(\.id))
        #expect(Set(first.candidates.map(\.id)).count == 2)
    }

    @Test func hardLinksAreCountedOnceAcrossCandidates() async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try box.npmProject("a")
        try box.npmProject("b")
        let original = try box.file("a/node_modules/blob", String(repeating: "c", count: 1_000_000))
        try FileManager.default.linkItem(atPath: original.path, toPath: box.path("b/node_modules/blob"))

        let plan = try await box.scan()

        let apparent = plan.candidates.reduce(0) { $0 + $1.apparentSize }
        let real = plan.candidates.reduce(0) { $0 + $1.realSize }
        #expect(apparent - real >= 1_000_000)
    }

    @Test func planIDsSortByTime() {
        let earlier = DependencyScanner.planID(at: Date(timeIntervalSince1970: 1_800_000_000))
        let later = DependencyScanner.planID(at: Date(timeIntervalSince1970: 1_800_000_061))

        #expect(earlier < later)
        #expect(earlier.wholeMatch(of: /\d{8}-\d{6}-[0-9a-f]{4}/) != nil)
    }

    @Test func ignoredAndGeneratedFilesAreNotActivity() throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try box.file("app/node_modules/dep.js")
        try box.file("app/.DS_Store")

        try box.file("app/.git/HEAD")
        let rules = [
            Rule(
                id: "r", match: .init(dirName: "node_modules"),
                require: .init(siblings: [".DS_Store"]), action: .delete)
        ]
        try box.ageDirectories()
        let activity = ProjectActivity.measure(
            directory: box.path("app"), rules: RuleIndex(rules), activeSince: box.now)

        // Only the folders' own dates are left: the files here are all newer.
        #expect(try #require(activity.newest) < box.now.addingTimeInterval(-99 * 86_400))
    }
}

extension ScanTests {
    /// Every folder left to read reports a message: after giving up, almost none may come.
    @Test(arguments: ["Procurando", "Atividade", "Verificando", "Medindo"])
    func givingUpStopsReadingTheDisk(stage: String) async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        // Levels for the walk, which reports once for each.
        try FileManager.default.createDirectory(
            atPath: box.path((0..<80).map { "n\($0)" }.joined(separator: "/")), withIntermediateDirectories: true)
        for index in 0..<80 {
            let folder = box.path("p\(index)")
            try FileManager.default.createDirectory(
                atPath: folder + "/node_modules/a", withIntermediateDirectories: true)
            for name in ["package.json", "package-lock.json", "node_modules/a/index.js"] {
                try Data("{}".utf8).write(to: URL(fileURLWithPath: folder + "/" + name))
            }
        }
        let config = Config(roots: [box.root.path], protectedPaths: [], idleDays: 0, rules: ScanSandbox.rules)
        let (signals, signal) = AsyncStream<Void>.makeStream()
        let gate = DispatchSemaphore(value: 0)
        let count = Counter()
        let scan = Task {
            try await DependencyScanner(config: config).scan(progress: { message in
                guard message.hasPrefix(stage) || count.current > 0, count.next() == 1 else { return }
                signal.yield()
                gate.wait()
            })
        }
        for await _ in signals { break }
        scan.cancel()
        gate.signal()
        await #expect(throws: CancellationError.self) { try await scan.value }
        // Each core may be finishing one.
        #expect(count.current <= ProcessInfo.processInfo.activeProcessorCount + 2)
    }

    @Test func plansSavedBeforeUnreadExistedStillOpen() throws {
        let old = try JSONDecoder().decode(Skipped.self, from: Data(#"{"path":"/a","reason":"b"}"#.utf8))
        #expect(old == Skipped(path: "/a", reason: "b") && old.unread == nil)
        let text = String(decoding: try JSONEncoder().encode(old), as: UTF8.self)
        #expect(!text.contains("unread"))
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var current: Int { lock.withLock { value } }
    func next() -> Int { lock.withLock { value += 1; return value } }
}
