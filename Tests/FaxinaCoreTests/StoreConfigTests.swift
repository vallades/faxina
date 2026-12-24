import Foundation
import Testing

@testable import FaxinaCore

@Suite struct StoreConfigTests {
    private func json(
        roots: String = #"["~/x"]"#, protected: String = "[]", idleDays: Int = 7, dirName: String = "node_modules"
    ) -> String {
        """
        {"roots": \(roots), "protectedPaths": \(protected), "idleDays": \(idleDays), "rules": [
          {"id": "r", "match": {"dirName": "\(dirName)"},
           "require": {"siblings": ["package.json"], "gitIgnored": true}, "action": "delete"}]}
        """
    }

    @Test func bundledDefaultsWhenThereIsNoUserFile() throws {
        try withTemporaryDirectory { directory in
            let config = try ConfigStore.load(from: nil, userURL: directory.appendingPathComponent("none.json"))
            #expect(config.idleDays == 30)
            #expect(config.rules.contains { $0.id == "node-modules" })
            // No folder is assumed: the user says where to look.
            #expect(config.roots.isEmpty)
        }
    }

    @Test func explicitFileKeepsWhatTheUserProtectsWhenActing() throws {
        try withTemporaryDirectory { directory in
            let user = directory.appendingPathComponent("user.json")
            let explicit = directory.appendingPathComponent("explicit.json")
            try write(json(protected: #"["keep-user"]"#), to: user)
            try write(json(protected: #"["keep-explicit"]"#), to: explicit)
            let base = directory.standardizedFileURL.path
            #expect(
                try ConfigStore.loadForApply(from: explicit, userURL: user).protectedPaths
                    == [base + "/keep-explicit", base + "/keep-user"])
            #expect(try ConfigStore.loadForApply(from: nil, userURL: user).protectedPaths == [base + "/keep-user"])
            try write("{ nope", to: user)
            #expect(throws: ConfigError.self) { try ConfigStore.loadForApply(from: explicit, userURL: user) }
        }
    }

    @Test func firstUseCreatesTheUserFileAndNeverReplacesIt() throws {
        try withTemporaryDirectory { directory in
            let user = directory.appendingPathComponent("new/config.json")
            try ConfigStore.createUserConfig(root: "/tmp/projects", at: user)
            let config = try ConfigStore.load(from: nil, userURL: user)
            #expect(config.roots == ["/tmp/projects"])
            #expect(config.rules.contains { $0.id == "node-modules" })
            #expect(throws: ConfigError.self) { try ConfigStore.createUserConfig(root: "/tmp/other", at: user) }
            #expect(try ConfigStore.load(from: nil, userURL: user).roots == ["/tmp/projects"])
        }
    }

    @Test func userFileWinsOverDefaultsAndExplicitFileWinsOverBoth() throws {
        try withTemporaryDirectory { directory in
            let user = directory.appendingPathComponent("user.json")
            let explicit = directory.appendingPathComponent("explicit.json")
            try write(json(idleDays: 1), to: user)
            try write(json(idleDays: 2), to: explicit)
            #expect(try ConfigStore.load(from: nil, userURL: user).idleDays == 1)
            #expect(try ConfigStore.load(from: explicit, userURL: user).idleDays == 2)
        }
    }

    @Test func expandsTildeAndMakesPathsAbsolute() throws {
        try withTemporaryDirectory { directory in
            let file = directory.appendingPathComponent("c.json")
            try write(json(roots: #"["~/x/", "sub/../other"]"#, protected: #"["~", "keep"]"#), to: file)
            let config = try ConfigStore.load(from: file)
            let home = (("~" as NSString).expandingTildeInPath)
            let base = directory.standardizedFileURL.path
            #expect(config.roots == [home + "/x", base + "/other"])
            #expect(config.protectedPaths == [home, base + "/keep"])
        }
    }

    @Test func clearErrors() throws {
        try withTemporaryDirectory { directory in
            let file = directory.appendingPathComponent("c.json")

            let cases = [
                ("{ nope", "JSON mal formado"),
                ("{}", "falta a chave"),
                (json().replacingOccurrences(of: "\"delete\"", with: "\"burn\""), "rules[0].action"),
                (json(idleDays: -1), "idleDays"),
                (json(dirName: "a/b"), "dirName"),
                (json(protected: #"[""]"#), "vazio"),
            ]
            for (content, expected) in cases {
                try write(content, to: file)
                let error = #expect(throws: ConfigError.self) { try ConfigStore.load(from: file) }
                let message = error?.errorDescription ?? ""
                #expect(message.contains(expected), "\(message)")
            }
        }
    }

    @Test func unknownKeysAreRejected() throws {
        try withTemporaryDirectory { directory in
            let file = directory.appendingPathComponent("c.json")
            let valid = json()
            let cases = [
                // The typo that silently dropped the Trash fallback.
                (#""gitIgnored": true"#, #""gitIgnored": true, "lockfile": ["x"]"#, "\"lockfile\" em rules[0].require"),
                (#""gitIgnored": true"#, #""gitignored": true"#, "\"gitignored\""),
                (#""idleDays""#, #""protectedPath": [], "idleDays""#, "\"protectedPath\" na raiz"),
                (#""action""#, #""regenarate": "x", "action""#, "\"regenarate\" em rules[0]"),
                (#""dirName""#, #""dirname": "x", "dirName""#, "em rules[0].match"),
            ]
            for (target, replacement, expected) in cases {
                try write(valid.replacingOccurrences(of: target, with: replacement), to: file)
                let error = #expect(throws: ConfigError.self) { try ConfigStore.load(from: file) }
                let message = error?.errorDescription ?? ""
                #expect(message.contains("chave desconhecida"), "\(message)")
                #expect(message.contains(expected), "\(message)")
            }
        }
    }

    @Test func syntaxErrorsGiveThePositionInPortuguese() throws {
        try withTemporaryDirectory { directory in
            let file = directory.appendingPathComponent("c.json")
            try write("{\n  \"roots\": [,]\n}", to: file)
            let error = #expect(throws: ConfigError.self) { try ConfigStore.load(from: file) }
            let message = error?.errorDescription ?? ""
            #expect(message.contains("JSON mal formado (linha 2, coluna "), "\(message)")
        }
    }

    @Test func missingExplicitFileAndBrokenUserLinkFail() throws {
        try withTemporaryDirectory { directory in
            let missing = directory.appendingPathComponent("missing.json")
            #expect(throws: ConfigError.fileNotFound(missing.path)) {
                try ConfigStore.load(from: missing)
            }
            let link = directory.appendingPathComponent("link.json")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: missing)
            #expect(throws: ConfigError.self) { try ConfigStore.load(from: nil, userURL: link) }
        }
    }

    @Test func rejectsDangerousRoots() throws {
        try withTemporaryDirectory { directory in
            let home = directory.appendingPathComponent("users/me")
            let projects = home.appendingPathComponent("projects")
            try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
            let link = directory.appendingPathComponent("home-link")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: home)

            var config = Config(roots: [], protectedPaths: [], idleDays: 0, rules: [])
            for root in ["/", home.path, home.path + "/", directory.path, link.path, projects.path + "/.."] {
                config.roots = [root]
                #expect(throws: ConfigError.self, "\(root)") { try ConfigStore.validate(config, home: home) }
            }
            config.roots = [projects.path]
            try ConfigStore.validate(config, home: home)
            config.idleDays = -1
            #expect(throws: ConfigError.self) { try ConfigStore.validate(config, home: home) }
        }
    }
}
