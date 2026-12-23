import Foundation
import Testing

@testable import FaxinaCore

private func status(_ url: URL) -> GitStatus {
    GitGuard().status(of: url)
}

private func isRepositoryInside(_ status: GitStatus, _ folder: String = "") -> Bool {
    guard case .containsRepository(let path) = status else { return false }
    return path.hasSuffix(folder)
}

private func isUnknown(_ status: GitStatus, containing text: String = "") -> Bool {
    guard case .unknown(let message) = status else { return false }
    return text.isEmpty || message.contains(text)
}

/// A committed project whose `node_modules` is ignored.
private func project(_ name: String = "app", ignore: String = "node_modules/\n") throws -> SafetySandbox {
    let sandbox = try SafetySandbox()
    try sandbox.repository(name, ignore: ignore)
    try sandbox.file("\(name)/package.json", "{}")
    try sandbox.commitAll(name)
    try sandbox.file("\(name)/node_modules/pkg/index.js")
    return sandbox
}

@Suite struct GitGuardStatusTests {
    @Test func notARepository() throws {
        let sandbox = try SafetySandbox()
        try sandbox.file("plain/node_modules/pkg/index.js")
        #expect(status(sandbox.path("plain/node_modules")) == .notARepository)
    }

    @Test func concurrentCalls() async throws {
        let sandbox = try project()
        let folder = sandbox.path("app/node_modules")
        await withTaskGroup(of: GitStatus.self) { group in
            for _ in 0..<40 { group.addTask { status(folder) } }
            for await result in group { #expect(result == .ignored) }
        }
    }

    @Test func ignored() throws {
        let sandbox = try project()
        #expect(status(sandbox.path("app/node_modules")) == .ignored)
        #expect(status(sandbox.path("app/node_modules/pkg")) == .ignored)
    }

    @Test func notIgnored() throws {
        let sandbox = try project()
        try sandbox.file("app/build/out.o")
        #expect(status(sandbox.path("app/build")) == .notIgnored)
    }

    @Test func negatedPatternIsNotIgnored() throws {
        let sandbox = try project(ignore: "node_modules/\nbuild\n!build\n")
        try sandbox.file("app/build/out.o")
        #expect(status(sandbox.path("app/build")) == .notIgnored)
    }

    @Test func partiallyIgnoredContentsAreNotIgnored() throws {
        let sandbox = try project(ignore: "node_modules/\nvendor/*\n!vendor/keep\n")
        try sandbox.file("app/vendor/keep")
        #expect(status(sandbox.path("app/vendor")) == .notIgnored)
    }

    @Test func selfIgnoringFolderIsIgnored() throws {
        let sandbox = try project()
        // As `uv venv` and `python -m venv` leave it.
        try sandbox.file("app/.venv/.gitignore", "*\n")
        try sandbox.file("app/.venv/lib/site.py")
        #expect(status(sandbox.path("app/.venv")) == .ignored)
    }

    @Test func oneAddableFileKeepsAFolderNotIgnored() throws {
        let sandbox = try project()
        try sandbox.file("app/.venv/.gitignore", "*\n!notes.txt\n")
        try sandbox.file("app/.venv/notes.txt")
        #expect(status(sandbox.path("app/.venv")) == .notIgnored)
    }

    @Test func selfIgnoringFolderWithTrackedFileIsKept() throws {
        let sandbox = try project()
        try sandbox.file("app/.venv/.gitignore", "*\n")
        try sandbox.file("app/.venv/keep.py")
        try sandbox.git(["add", "-f", ".venv/keep.py"], in: "app")
        #expect(status(sandbox.path("app/.venv")) == .hasTrackedFiles)
    }

    @Test func repositoryInsideAFolderThatIsNotIgnored() throws {
        let sandbox = try project()
        try sandbox.file("app/build/out.o")
        try sandbox.repository("app/build/clone")
        #expect(isRepositoryInside(status(sandbox.path("app/build")), "/build/clone"))
    }

    @Test func messagesAreInPortuguese() throws {
        let sandbox = try project()
        try sandbox.directory("app/node_modules/locked")
        chmod(sandbox.path("app/node_modules/locked").path, 0)
        guard case .unknown(let unreadable) = status(sandbox.path("app/node_modules")) else {
            Issue.record("expected .unknown")
            return
        }
        #expect(unreadable.contains("não foi possível ler"))
        #expect(unreadable.hasSuffix("sem permissão"))

        let missing = GitGuard(executableURL: sandbox.path("no-such-git"))
        guard case .unknown(let noGit) = missing.status(of: sandbox.path("app/node_modules/pkg")) else {
            Issue.record("expected .unknown")
            return
        }
        #expect(noGit == "não foi possível executar o Git: não existe")

        try sandbox.file("app/.git/index", "not an index at all")
        guard case .unknown(let corrupted) = status(sandbox.path("app/node_modules/pkg")) else {
            Issue.record("expected .unknown")
            return
        }
        #expect(corrupted.hasPrefix("resposta inesperada do git"))
        #expect(!corrupted.contains("fatal"))
    }

    @Test func trackedFileWinsOverIgnore() throws {
        let sandbox = try project()
        try sandbox.git(["add", "-f", "node_modules/pkg/index.js"], in: "app")
        #expect(status(sandbox.path("app/node_modules")) == .hasTrackedFiles)
    }

    @Test func trackedFilesFoundWhateverTheCallerSpelling() throws {
        let sandbox = try project()
        try sandbox.git(["add", "-f", "node_modules/pkg/index.js"], in: "app")
        let upper = sandbox.path("app/NODE_MODULES")
        guard FileManager.default.fileExists(atPath: upper.path) else { return }
        #expect(status(upper) == .hasTrackedFiles)
    }

    @Test func trackedFilesFoundAfterCaseOnlyRename() throws {
        let sandbox = try project(ignore: "dist/\n")
        try sandbox.file("app/Dist/keep")
        try sandbox.git(["add", "-f", "Dist/keep"], in: "app")
        try FileManager.default.moveItem(at: sandbox.path("app/Dist"), to: sandbox.path("app/dist"))
        #expect(status(sandbox.path("app/dist")) == .hasTrackedFiles)
    }

    @Test func folderThatIsTheRepository() throws {
        let sandbox = try project()
        #expect(status(sandbox.path("app")) == .hasTrackedFiles)
        try sandbox.repository("empty")
        #expect(status(sandbox.path("empty")) == .isRepository)
    }

    @Test func spacesAndUnicode() throws {
        let sandbox = try SafetySandbox()
        // Decomposed accent on disk, composed one in the ignore file.
        let name = "meu projeto e\u{301} 🚀"
        let folder = "saída com espaço"
        try sandbox.repository(name, ignore: "\(folder.precomposedStringWithCanonicalMapping)/\n:odd*/\n")
        try sandbox.commitAll(name)
        try sandbox.file("\(name)/\(folder.decomposedStringWithCanonicalMapping)/a b.txt")
        try sandbox.file("\(name)/:odd [x]*/a")
        let target = sandbox.path("\(name)/\(folder)")
        #expect(status(target) == .ignored)
        try sandbox.git(["add", "-f", "\(folder)/a b.txt"], in: name)
        #expect(status(target) == .hasTrackedFiles)
        // Would be read as pathspec magic if handed to git unguarded.
        #expect(status(sandbox.path("\(name)/:odd [x]*")) == .ignored)
    }

    @Test func worktreeWithGitFile() throws {
        let sandbox = try project()
        try sandbox.git(["worktree", "add", "-q", "../tree", "-b", "other"], in: "app")
        try sandbox.file("tree/node_modules/pkg/index.js")
        #expect(status(sandbox.path("tree/node_modules")) == .ignored)
        try sandbox.git(["add", "-f", "node_modules/pkg/index.js"], in: "tree")
        #expect(status(sandbox.path("tree/node_modules")) == .hasTrackedFiles)
    }

    @Test func submodule() throws {
        let sandbox = try project()
        try sandbox.repository("library", ignore: "dist/\n")
        try sandbox.commitAll("library")
        try sandbox.git(["submodule", "add", "-q", sandbox.path("library").path, "deps/library"], in: "app")
        try sandbox.commitAll("app")
        try sandbox.git(["config", "core.excludesFile", "/dev/null"], in: "app/deps/library")
        try sandbox.file("app/deps/library/dist/out.js")

        #expect(status(sandbox.path("app/deps/library/dist")) == .ignored)
        #expect(status(sandbox.path("app/deps/library")) == .hasTrackedFiles)
        #expect(status(sandbox.path("app/deps")) == .hasTrackedFiles)
    }

    @Test func outerRepositoryTrackingIsRespected() throws {
        let sandbox = try SafetySandbox()
        try sandbox.repository("outer")
        try sandbox.file("outer/inner/dist/vendored.js")
        try sandbox.commitAll("outer")
        try sandbox.repository("outer/inner", ignore: "dist/\n")
        #expect(status(sandbox.path("outer/inner/dist")) == .hasTrackedFiles)
    }
}

@Suite struct GitGuardNestedRepositoryTests {
    @Test func dependencyClonedIntoIgnoredFolder() throws {
        let sandbox = try project()
        try sandbox.repository("app/node_modules/dep")
        try sandbox.file("app/node_modules/dep/work.js")
        #expect(isRepositoryInside(status(sandbox.path("app/node_modules")), "/node_modules/dep"))
        #expect(status(sandbox.path("app/node_modules/dep")) == .isRepository)
    }

    @Test func gitFileDeepInside() throws {
        let sandbox = try project()
        try sandbox.file("app/node_modules/a/b/c/.git", "gitdir: /nowhere\n")
        #expect(isRepositoryInside(status(sandbox.path("app/node_modules")), "/a/b/c"))
    }

    @Test func bareRepositoryInside() throws {
        let sandbox = try project()
        try sandbox.directory("app/node_modules/mirror")
        try sandbox.git(["init", "-q", "--bare"], in: "app/node_modules/mirror")
        #expect(isRepositoryInside(status(sandbox.path("app/node_modules")), "/mirror"))
    }

    @Test func outsideAnyRepositoryStillRefused() throws {
        let sandbox = try SafetySandbox()
        try sandbox.repository("plain/node_modules/dep")
        #expect(isRepositoryInside(status(sandbox.path("plain/node_modules")), "/dep"))
    }

    @Test func linkToARepositoryIsNotFollowed() throws {
        let sandbox = try project()
        try sandbox.repository("elsewhere")
        try sandbox.link("app/node_modules/linked", to: sandbox.path("elsewhere"))
        #expect(status(sandbox.path("app/node_modules")) == .ignored)
    }
}

@Suite struct GitGuardFailureTests {
    @Test func unusableTargets() throws {
        let sandbox = try project()
        let link = try sandbox.link("app/link", to: sandbox.path("app/node_modules"))
        #expect(isUnknown(status(sandbox.path("app/gone"))))
        #expect(isUnknown(status(sandbox.path("app/package.json"))))
        #expect(isUnknown(status(link)))
        #expect(isUnknown(status(sandbox.path("app/.git/objects")), containing: ".git"))
    }

    @Test func brokenRepository() throws {
        let sandbox = try SafetySandbox()
        try sandbox.directory("broken/.git")
        try sandbox.directory("broken/node_modules")
        #expect(isUnknown(status(sandbox.path("broken/node_modules"))))
    }

    @Test func brokenRepositoryInsideAHealthyOne() throws {
        let sandbox = try project()
        try sandbox.directory("app/sub/.git")
        try sandbox.directory("app/sub/node_modules")
        #expect(isUnknown(status(sandbox.path("app/sub/node_modules"))))
    }

    @Test func corruptedIndex() throws {
        let sandbox = try project()
        try sandbox.file("app/.git/index", "not an index at all")
        #expect(isUnknown(status(sandbox.path("app/node_modules"))))
    }

    @Test func unreadableSubfolder() throws {
        let sandbox = try project()
        try sandbox.directory("app/node_modules/locked")
        chmod(sandbox.path("app/node_modules/locked").path, 0)
        #expect(isUnknown(status(sandbox.path("app/node_modules")), containing: "não foi possível ler"))
    }

    @Test func gitUnavailableOrMisbehaving() throws {
        let sandbox = try project()
        try sandbox.file("plain/node_modules/a")
        let chatty = try sandbox.file("chatty.sh", "#!/bin/sh\necho surprise\n")
        let slow = try sandbox.file("slow.sh", "#!/bin/sh\nexec sleep 20\n")
        chmod(chatty.path, 0o755)
        chmod(slow.path, 0o755)
        let guardians = [
            GitGuard(executableURL: sandbox.path("no-such-git")),
            GitGuard(executableURL: URL(fileURLWithPath: "/usr/bin/false")),
            GitGuard(executableURL: URL(fileURLWithPath: "/usr/bin/true")),
            GitGuard(executableURL: chatty),
            GitGuard(executableURL: slow, timeout: 0.3),
        ]
        for guardian in guardians {
            for folder in ["app/node_modules", "plain/node_modules"] {
                let result = guardian.status(of: sandbox.path(folder))
                #expect(isUnknown(result), "\(guardian.executableURL.path): \(result)")
            }
        }
    }

    @Test func neverRunsConfiguredCommands() throws {
        let sandbox = try project()
        let marker = sandbox.path("ran")
        let script = try sandbox.file("evil.sh", "#!/bin/sh\ntouch '\(marker.path)'\n")
        chmod(script.path, 0o755)
        try sandbox.git(["config", "core.fsmonitor", script.path], in: "app")
        for hook in ["post-index-change", "reference-transaction"] {
            let url = try sandbox.file("app/.git/hooks/\(hook)", "#!/bin/sh\ntouch '\(marker.path)'\n")
            chmod(url.path, 0o755)
        }
        try sandbox.git(["config", "core.hooksPath", sandbox.path("app/.git/hooks").path], in: "app")
        try? FileManager.default.removeItem(at: marker)
        #expect(status(sandbox.path("app/node_modules")) == .ignored)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }
}
