import Foundation
import Testing

@testable import FaxinaCore

/// Which lockfile and which files count for a project, and what Git excludes.
@Suite struct ScanRelationTests {
    // MARK: - Ancestor lockfiles

    @Test func strayLockfileInAGroupingFolderDoesNotCount() async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        // In the scan root and in a folder that only groups projects.
        try box.file("pnpm-lock.yaml")
        try box.file("group/package-lock.json")
        try box.npmProject("group/app", lockfile: nil)

        let candidate = try #require(try await box.scan().candidates.first)

        #expect(candidate.action == .trash)
        #expect(candidate.risk == .medium)
        #expect(candidate.projectPath == box.path("group/app"))
    }

    @Test func lockfileInTheSameRepositoryCounts() async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try box.file("repo/package-lock.json")
        try box.file("repo/.gitignore", "node_modules\n")
        try box.npmProject("repo/tools/app", lockfile: nil)
        try box.git("repo", "init", "-q")

        let candidate = try #require(try await box.scan().candidates.first)

        #expect(candidate.action == .delete)
        #expect(candidate.projectPath == box.path("repo"))
        // No workspace lists it, so the root lockfile may not cover it.
        #expect(candidate.risk == .medium)
        #expect(candidate.reason.contains("confira"))
    }

    @Test func dotfilesRepositoryDoesNotRelateProjects() async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try box.file("home/.gitignore", "node_modules\n")
        try box.file("home/code/package-lock.json")
        try box.npmProject("home/code/app", lockfile: nil)
        try box.git("home", "init", "-q")

        let candidate = try #require(
            try await box.scan(roots: ["home/code"], home: "home").candidates.first)

        #expect(candidate.action == .trash)
        #expect(candidate.projectPath == box.path("home/code/app"))
    }

    @Test(arguments: [
        ("package-lock.json", "package.json", #"{"workspaces": ["packages/*"]}"#),
        ("yarn.lock", "package.json", #"{"workspaces": {"packages": ["./packages/**"]}}"#),
        ("pnpm-lock.yaml", "pnpm-workspace.yaml", "# x\npackages:\n  - \"packages/*\" # y\n  - '!packages/skip'\n"),
        ("pnpm-lock.yaml", "pnpm-workspace.yaml", "packages: ['apps/*', 'packages/*']\n"),
    ])
    func declaredWorkspaceMemberUsesTheRootLockfile(
        lockfile: String, manifest: String, content: String
    ) async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try box.file("mono/\(lockfile)")
        try box.file("mono/\(manifest)", content)
        try box.npmProject("mono/packages/a", lockfile: nil)
        try box.npmProject("mono/elsewhere/b", lockfile: nil)

        let rules = [
            Rule(
                id: "node-modules", match: .init(dirName: "node_modules"),
                require: .init(siblings: ["package.json"], lockfiles: [lockfile]), action: .delete)
        ]
        let plan = try await box.scan(rules: rules)

        let member = try #require(
            plan.candidates.first { $0.path == box.path("mono/packages/a/node_modules") })
        #expect(member.action == .delete)
        #expect(member.projectPath == box.path("mono"))
        #expect(!member.reason.contains("confira"))
        let outsider = try #require(
            plan.candidates.first { $0.path == box.path("mono/elsewhere/b/node_modules") })
        #expect(outsider.action == .trash)
    }

    @Test func workspaceMembership() throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try box.file(
            "py/pyproject.toml",
            """
            [project]
            members = ["nope"]
            [tool.uv.workspace]
            members = [
              "libs/*",  # comment
              'apps/api',
            ]
            exclude = ["libs/old"]
            """)
        func declares(_ member: String, _ lockfile: String?) -> Bool {
            Workspace.declares(box.path("py"), member: box.path("py/" + member), lockfile: lockfile)
        }
        #expect(declares("libs/core", "uv.lock"))
        #expect(declares("apps/api", nil))
        #expect(!declares("libs/old", "uv.lock"))
        #expect(!declares("libs/core/deeper", "uv.lock"))
        #expect(!declares("nope", "uv.lock"))
        // Another tool's lockfile is not explained by this declaration.
        #expect(!declares("libs/core", "package-lock.json"))
    }

    // MARK: - Idle detection

    @Test func workAnywhereInTheRepositoryKeepsItsFolders() async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try box.file("mono/.gitignore", "node_modules\n.next\n")
        try box.npmProject("mono/apps/web")
        try box.file("mono/apps/web/.next/cache")
        try box.git("mono", "init", "-q")
        #expect(try await box.scan().candidates.count == 2)

        try box.file("mono/libs/ui/button.js", ageDays: 1)

        #expect(try await box.scan().candidates.isEmpty)
    }

    @Test func workAnywhereInTheWorkspaceKeepsFoldersWithoutLockfileRules() async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try box.file("mono/package.json", #"{"workspaces": ["apps/*"]}"#)
        try box.npmProject("mono/apps/web", lockfile: nil)
        try box.file("mono/apps/web/.next/cache")
        try box.file("mono/libs/ui/button.js", ageDays: 1)

        let plan = try await box.scan()

        #expect(!box.candidatePaths(plan).contains(box.path("mono/apps/web/.next")))
    }

    @Test func recentCommitKeepsTheProject() async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try box.npmProject("app")
        try box.file("app/.gitignore", "node_modules\n")
        try box.git("app", "init", "-q")
        // No file in the project is newer, only the reflog.
        try box.git("app", "commit", "-q", "--allow-empty", "-m", "today")

        let plan = try await box.scan()

        #expect(plan.candidates.isEmpty)
        #expect(box.skipReason(plan, "app/node_modules")?.contains("ativo") == true)
    }

    @Test func commitInALinkedWorktreeKeepsTheMainCheckout() async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try box.npmProject("app")
        try box.file("app/.gitignore", "node_modules\n")
        try box.git("app", "init", "-q")
        try box.file("app/.git/worktrees/feature/logs/HEAD", ageDays: 1)

        let plan = try await box.scan()

        #expect(plan.candidates.isEmpty)
    }

    @Test func sourceFolderSharingARuleNameCountsAsActivity() async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try box.npmProject("app")
        // No Cargo.toml beside it: not the build output of any rule.
        try box.file("app/src/target/aim.js", ageDays: 1)

        #expect(try await box.scan().candidates.isEmpty)
    }

    // MARK: - Linked worktrees

    /// A repository in `app` with a linked worktree beside it for each name,
    /// everything untouched for a long time, git logs included.
    private func repository(_ box: ScanSandbox, worktrees: [String]) throws {
        try box.npmProject("app")
        try box.file("app/.gitignore", "node_modules\n")
        try box.git("app", "init", "-q")
        try box.git("app", "add", ".")
        try box.git("app", "commit", "-q", "-m", "first")
        for name in worktrees {
            try box.git("app", "worktree", "add", "-q", "-b", name, box.path(name))
        }
        try age(box)
    }

    /// `git` writes files dated today; only what a test edits afterwards is recent.
    private func age(_ box: ScanSandbox) throws {
        let old = box.now.addingTimeInterval(-100.5 * 86_400)
        let files = try #require(FileManager.default.enumerator(atPath: box.path("")))
        for case let name as String in files {
            try FileManager.default.setAttributes(
                [.modificationDate: old], ofItemAtPath: box.path(name))
        }
    }

    @Test func uncommittedEditInALinkedWorktreeKeepsTheMainCheckout() async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try repository(box, worktrees: ["feature"])
        #expect(
            box.candidatePaths(try await box.scan(roots: ["app"])) == [box.path("app/node_modules")])

        try box.file("feature/index.js", "changed", ageDays: 1)
        let plan = try await box.scan(roots: ["app"])

        #expect(plan.candidates.isEmpty)
        #expect(box.skipReason(plan, "app/node_modules")?.contains("ativo") == true)
    }

    @Test(arguments: ["app/index.js", "other/index.js"])
    func uncommittedEditElsewhereKeepsALinkedWorktree(edited: String) async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try repository(box, worktrees: ["feature", "other"])
        try box.file("feature/node_modules/dep/index.js")
        #expect(
            box.candidatePaths(try await box.scan(roots: ["feature"]))
                == [box.path("feature/node_modules")])

        try box.file(edited, "changed", ageDays: 1)
        let plan = try await box.scan(roots: ["feature"])

        #expect(plan.candidates.isEmpty)
        #expect(box.skipReason(plan, "feature/node_modules")?.contains("ativo") == true)
    }

    @Test func removedWorktreeFolderIsIgnored() async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try repository(box, worktrees: ["feature"])
        try FileManager.default.removeItem(atPath: box.path("feature"))

        let candidate = try #require(try await box.scan().candidates.first)

        #expect(candidate.path == box.path("app/node_modules"))
        #expect(candidate.risk == .low)
    }

    @Test func unreadableWorktreeKeepsTheFolder() async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try repository(box, worktrees: ["feature"])
        let feature = box.path("feature")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: feature)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: feature)
        }

        let plan = try await box.scan(roots: ["app"])

        #expect(plan.candidates.isEmpty)
        #expect(plan.skipped.contains { $0.reason.contains("não pôde ser lida") })
    }

    @Test(arguments: [("gitdir", "not a path"), ("locked", "removable drive")])
    func worktreeThatCannotBeCheckedKeepsTheFolder(file: String, content: String) async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try repository(box, worktrees: ["feature"])
        try box.file("app/.git/worktrees/feature/" + file, content)
        // A locked worktree may be on a drive that is not mounted: not the same as removed.
        if file == "locked" { try FileManager.default.removeItem(atPath: box.path("feature")) }

        let plan = try await box.scan(roots: ["app"])

        #expect(plan.candidates.isEmpty)
        #expect(plan.skipped.contains { $0.reason.contains("não pôde ser lida") })
    }

    // MARK: - Submodules and worktrees

    /// `super` with a submodule in `super/sub` that has an idle `node_modules`.
    private func superproject(_ box: ScanSandbox) throws {
        try box.file("lib/package.json", "{}")
        try box.file("lib/package-lock.json")
        try box.file("lib/index.js")
        try box.file("lib/.gitignore", "node_modules\n")
        try box.file("super/readme.md")
        try box.file("super/.gitignore", "node_modules\n")
        for name in ["lib", "super"] {
            try box.git(name, "init", "-q")
            try box.git(name, "add", ".")
            try box.git(name, "commit", "-q", "-m", "first")
        }
        try box.git(
            "super", "-c", "protocol.file.allow=always", "submodule", "add", "-q", box.path("lib"), "sub")
        try box.git("super", "commit", "-q", "-m", "submodule")
        try box.file("super/sub/node_modules/dep/index.js")
    }

    @Test(arguments: ["feature/readme.md", "subfeature/index.js"])
    func editInAWorktreeKeepsTheSubmoduleFolders(edited: String) async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try superproject(box)
        try box.git("super", "worktree", "add", "-q", "-b", "feature", box.path("feature"))
        try box.git("super/sub", "worktree", "add", "-q", "-b", "subfeature", box.path("subfeature"))
        try age(box)
        #expect(
            box.candidatePaths(try await box.scan(roots: ["super"]))
                == [box.path("super/sub/node_modules")])

        try box.file(edited, "changed", ageDays: 1)

        #expect(try await box.scan(roots: ["super"]).candidates.isEmpty)
    }

    @Test func editInTheSuperprojectKeepsASubmoduleInsideItsWorktree() async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try superproject(box)
        try box.git("super", "worktree", "add", "-q", "-b", "feature", box.path("feature"))
        try box.git(
            "feature", "-c", "protocol.file.allow=always", "submodule", "update", "-q", "--init")
        try box.file("feature/sub/node_modules/dep/index.js")
        try age(box)
        #expect(
            box.candidatePaths(try await box.scan(roots: ["feature"]))
                == [box.path("feature/sub/node_modules")])

        try box.file("super/readme.md", "changed", ageDays: 1)

        #expect(try await box.scan(roots: ["feature"]).candidates.isEmpty)
    }

    @Test func editInTheSuperprojectKeepsAnOlderSubmodule() async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try box.file("super/readme.md")
        try box.file("super/.gitmodules", "[submodule \"sub\"]\n\tpath = sub\n\turl = ../lib\n")
        // A real `.git` folder inside, as old Git versions left it.
        try box.npmProject("super/sub")
        try box.file("super/sub/.gitignore", "node_modules\n")
        for name in ["super/sub", "super"] {
            try box.git(name, "init", "-q")
        }
        try age(box)
        #expect(
            box.candidatePaths(try await box.scan(roots: ["super"]))
                == [box.path("super/sub/node_modules")])

        try box.file("super/readme.md", "changed", ageDays: 1)

        #expect(try await box.scan(roots: ["super"]).candidates.isEmpty)
    }

    // MARK: - Git, whatever `gitIgnored` says

    @Test func gitIgnoredFalseOnlyRelaxesTheNotIgnoredCase() async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        for name in ["loose", "tracked", "cloned"] {
            try box.npmProject(name)
            try box.git(name, "init", "-q")
        }
        try box.git("tracked", "add", "-f", "node_modules")
        try box.file("cloned/node_modules/dep/.git/HEAD")
        let rules = [
            Rule(
                id: "node-modules", match: .init(dirName: "node_modules"),
                require: .init(siblings: ["package.json"], gitIgnored: false), action: .delete)
        ]

        let plan = try await box.scan(rules: rules)

        #expect(box.candidatePaths(plan) == [box.path("loose/node_modules")])
        #expect(plan.candidates.first?.risk == .medium)
        #expect(box.skipReason(plan, "tracked/node_modules")?.contains("versionados") == true)
        #expect(box.skipReason(plan, "cloned/node_modules")?.contains("repositório Git dentro") == true)
    }

    @Test func selfIgnoringVirtualEnvironmentIsACandidate() async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try box.file("py/pyproject.toml")
        try box.file("py/uv.lock")
        try box.git("py", "init", "-q")
        try box.file("py/.venv/.gitignore", "*\n")
        try box.file("py/.venv/pyvenv.cfg")
        let rules = [
            Rule(
                id: "python-dot-venv", match: .init(dirName: ".venv"),
                require: .init(siblings: ["pyproject.toml"], lockfiles: ["uv.lock"]), action: .delete)
        ]

        let candidate = try #require(try await box.scan(rules: rules).candidates.first)

        #expect(candidate.path == box.path("py/.venv"))
        // Installed by hand is possible: never certain.
        #expect(candidate.risk == .medium)
    }
}
