import Foundation
import Testing

@testable import FaxinaCore

/// Folders that match a rule and still must not be deleted.
@Suite struct ContentGuardTests {
    private func rule(_ dirName: String, sibling: String) -> Rule {
        Rule(
            id: dirName, match: .init(dirName: dirName),
            require: .init(siblings: [sibling], gitIgnored: false), action: .delete)
    }

    @Test(arguments: [
        ("target", "Cargo.toml", "deploy/program-keypair.json"),
        (".gradle", "build.gradle", "gradle.properties"),
        (".gradle", "build.gradle", "release.jks"),
        (".venv", "pyproject.toml", "notes/only-copy.txt"),
        ("venv", "pyproject.toml", "data.sqlite"),
    ])
    func keepsWhatABuildCannotRecreate(folder: String, sibling: String, content: String) async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try box.file("app/" + sibling)
        try box.file("app/\(folder)/\(content)")

        let plan = try await box.scan(rules: [rule(folder, sibling: sibling)])

        #expect(plan.candidates.isEmpty)
        #expect(plan.skipped.map(\.path) == [box.path("app/" + folder)])
    }

    @Test(arguments: [
        ("target", "Cargo.toml", "Anchor.toml", "debug/out"),
        (".venv", "pyproject.toml", "uv.lock", "pyvenv.cfg"),
        ("env-custom", "pyproject.toml", "uv.lock", "pyvenv.cfg"),
    ])
    func whatMayNotComeBackTheSameIsNeverCertain(
        folder: String, sibling: String, other: String, content: String
    ) async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try box.file("app/" + sibling)
        try box.file("app/" + other)
        try box.file("app/\(folder)/\(content)")

        let candidate = try #require(try await box.scan(rules: [rule(folder, sibling: sibling)]).candidates.first)

        #expect(candidate.risk == .medium)
        #expect(Applier.action(planned: candidate, current: candidate) == .trash)
    }

    @Test func aFolderUnpackedTodayWithOldFileDatesIsActivity() async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try box.npmProject("app")
        try box.file("app/src/old.js")
        try box.ageDirectories()
        // As an archive or a copy that keeps dates would leave it.
        try box.file("app/src/new/copied.js")
        let old: [FileAttributeKey: Any] = [.modificationDate: box.now.addingTimeInterval(-100 * 86_400)]
        try FileManager.default.setAttributes(old, ofItemAtPath: box.path("app/src/new"))

        let activity = ProjectActivity.measure(
            directory: box.path("app"), rules: RuleIndex(ScanSandbox.rules),
            activeSince: box.now.addingTimeInterval(-30 * 86_400))

        #expect(try #require(activity.newest) > box.now.addingTimeInterval(-86_400))
    }

    @Test func aRuleOfTheUsersCannotHideTheirWork() async throws {
        let box = try ScanSandbox()
        defer { box.remove() }
        try box.npmProject("app")
        try box.file("app/src/main.js", ageDays: 0)

        let plan = try await box.scan(rules: ScanSandbox.rules + [rule("src", sibling: "package.json")])

        #expect(plan.candidates.isEmpty)
    }
}
