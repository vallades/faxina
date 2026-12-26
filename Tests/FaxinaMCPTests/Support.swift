import Foundation
import Testing

@testable import FaxinaCore
@testable import FaxinaMCP

/// A made-up home folder, with projects, plans and settings of its own.
struct Sandbox: Sendable {
    /// Never in an answer.
    static let person = "pessoa-secreta"

    final class Settings: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Config
        init(_ value: Config) { self.value = value }
        var config: Config {
            get { lock.withLock { value } }
            set { lock.withLock { value = newValue } }
        }
    }

    let root: URL
    let home: URL
    let settings: Settings

    init(enabled: Bool = true) throws {
        let base = ProcessInfo.processInfo.environment["FAXINA_TEST_DIR"].flatMap { $0.isEmpty ? nil : $0 }
            .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory
        let folder = base.appendingPathComponent("faxina-mcp-\(UUID().uuidString).noindex", isDirectory: true)
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent(Self.person + "/codigo"), withIntermediateDirectories: true)
        let physical = try #require(realpath(folder.path, nil))
        defer { free(physical) }
        root = URL(fileURLWithPath: String(cString: physical), isDirectory: true)
        home = root.appendingPathComponent(Self.person)
        settings = Settings(
            Config(
                roots: [home.appendingPathComponent("codigo").path], protectedPaths: [], idleDays: 0,
                rules: [
                    Rule(
                        id: "node-modules", match: .init(dirName: "node_modules"),
                        require: .init(siblings: ["package.json"], lockfiles: ["package-lock.json"]), action: .delete,
                        regenerate: "instalar as dependências do projeto")
                ]))
        if enabled { try assistants.setEnabled(true) }
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
    func url(_ relative: String) -> URL { home.appendingPathComponent(relative) }
    func exists(_ relative: String) -> Bool { FileManager.default.fileExists(atPath: url(relative).path) }

    var assistants: AssistantStore { AssistantStore(fileURL: url(".faxina/assistants.json")) }
    var plans: PlanStore { PlanStore(directory: url(".faxina/plans")) }
    var suggestions: SuggestionStore { SuggestionStore(fileURL: url(".faxina/suggestion.json")) }
    var savedPlans: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: url(".faxina/plans").path)) ?? []).sorted()
    }

    var tools: Toolbox {
        Toolbox(
            config: { [settings] in settings.config }, plans: plans, assistants: assistants,
            suggestions: suggestions, space: { DiskSpace(total: 100_000_000_000, free: 40_000_000_000) }, home: home)
    }

    func file(_ relative: String, _ text: String = "x") throws {
        let target = url(relative)
        try FileManager.default.createDirectory(
            at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: target)
    }

    /// `node_modules` outside Git, with a lockfile: goes to the Trash.
    func project(_ name: String, kilobytes: Int = 4) throws {
        try file("codigo/\(name)/package.json", "{}")
        try file("codigo/\(name)/package-lock.json", "{}")
        try file("codigo/\(name)/node_modules/pacote/index.js", String(repeating: "x", count: kilobytes * 1000))
    }

    /// The same in a repository that ignores it: can be deleted for good.
    func repository(_ name: String) throws {
        try project(name)
        try file("codigo/\(name)/.gitignore", "node_modules/\n")
        for arguments in [
            ["init", "-q"], ["add", "-A"],
            ["-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-q", "-m", "test"],
        ] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-C", url("codigo/" + name).path] + arguments
            try process.run()
            process.waitUntilExit()
            try #require(process.terminationStatus == 0)
        }
    }

    func call(_ tool: Toolbox.Tool, _ arguments: JSON = [:]) async throws -> JSON {
        try await tools.run(tool, arguments, progress: {})
    }

    /// What was refused, or `nil` if it was not.
    func refusal(_ tool: Toolbox.Tool, _ arguments: JSON = [:]) async -> String? {
        do {
            _ = try await call(tool, arguments)
            return nil
        } catch {
            return (error as? ToolboxError)?.message ?? "\(error)"
        }
    }
}

extension JSON {
    var items: [JSON] { if case .array(let list) = self { list } else { [] } }
    var number: Int? { if case .int(let value) = self { value } else { nil } }
    var line: String { String(decoding: data, as: UTF8.self) }
}
