import Foundation
import Testing

@testable import FaxinaCore

@Suite struct UserSettingsTests {
    private let document = """
        {"roots": ["/work"], "protectedPaths": ["/keep", "~/also"], "idleDays": 7, "rules": [
          {"id": "mine", "match": {"dirName": "cache-dir"},
           "require": {"siblings": ["package.json"], "gitIgnored": true}, "action": "trash"}]}
        """

    @Test func savingKeepsOtherKeysAndACopyOfTheOldFile() throws {
        try withTemporaryDirectory { directory in
            let file = directory.appendingPathComponent("config.json")
            try write(document, to: file)
            let before = try ConfigStore.userSettings(at: file)
            var after = before
            after.roots.append("/more")
            after.idleDays = 3

            try ConfigStore.saveUserSettings(after, replacing: before, at: file)

            #expect(try ConfigStore.userSettings(at: file) == after)
            #expect(try ConfigStore.load(from: nil, userURL: file).rules.map(\.id) == ["mine"])
            #expect(try String(contentsOf: file.appendingPathExtension("bak"), encoding: .utf8) == document)
            let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
            #expect(mode == 0o600)
        }
    }

    @Test func pathsKeepTheSpellingTheyHad() throws {
        try withTemporaryDirectory { directory in
            let file = directory.appendingPathComponent("config.json")
            try write(document.replacingOccurrences(of: #""/keep""#, with: #""relative/keep""#), to: file)
            var before = try ConfigStore.userSettings(at: file)
            var after = before
            after.idleDays = 1
            try ConfigStore.saveUserSettings(after, replacing: before, at: file)

            before = after
            after.protectedPaths.append("/added")
            try ConfigStore.saveUserSettings(after, replacing: before, at: file)

            let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
            #expect(saved?["protectedPaths"] as? [String] == ["relative/keep", "~/also", "/added"])
            #expect(saved?["roots"] as? [String] == ["/work"])
        }
    }

    @Test func firstSaveCreatesTheFileFromTheDefaults() throws {
        try withTemporaryDirectory { directory in
            let file = directory.appendingPathComponent("new/config.json")
            let before = try ConfigStore.userSettings(at: file)
            #expect(before.roots.isEmpty)
            var after = before
            after.roots = ["/work"]
            after.protectedPaths = ["/keep"]

            try ConfigStore.saveUserSettings(after, replacing: before, at: file)

            #expect(try ConfigStore.userSettings(at: file) == after)
            #expect(try ConfigStore.load(from: nil, userURL: file).rules.contains { $0.id == "node-modules" })
        }
    }

    @Test func aBrokenFileIsNeverReplaced() throws {
        try withTemporaryDirectory { directory in
            let file = directory.appendingPathComponent("config.json")
            try write("{ nope", to: file)
            let empty = UserSettings(roots: [], protectedPaths: [], idleDays: 30)
            #expect(throws: ConfigError.self) {
                try ConfigStore.saveUserSettings(empty, replacing: empty, at: file)
            }
            #expect(try String(contentsOf: file, encoding: .utf8) == "{ nope")
        }
    }

    @Test func aLinkIsNeverReplaced() throws {
        try withTemporaryDirectory { directory in
            let target = directory.appendingPathComponent("elsewhere.json")
            let link = directory.appendingPathComponent("config.json")
            try write(document, to: target)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
            let before = try ConfigStore.userSettings(at: link)
            var after = before
            after.protectedPaths = []
            #expect(throws: ConfigError.self) {
                try ConfigStore.saveUserSettings(after, replacing: before, at: link)
            }
            #expect(try String(contentsOf: target, encoding: .utf8) == document)
        }
    }

    @Test func aChangeMadeMeanwhileIsNotOverwritten() throws {
        try withTemporaryDirectory { directory in
            let file = directory.appendingPathComponent("config.json")
            try write(document, to: file)
            let onScreen = try ConfigStore.userSettings(at: file)
            let edited = document.replacingOccurrences(of: #""/keep""#, with: #""/keep", "/new-protection""#)
            try write(edited, to: file)
            var after = onScreen
            after.idleDays = 1
            #expect(throws: ConfigError.self) {
                try ConfigStore.saveUserSettings(after, replacing: onScreen, at: file)
            }
            #expect(try String(contentsOf: file, encoding: .utf8) == edited)
        }
    }

    @Test func dangerousOrRelativePathsAreRefused() throws {
        try withTemporaryDirectory { directory in
            let file = directory.appendingPathComponent("config.json")
            try write(document, to: file)
            let before = try ConfigStore.userSettings(at: file)
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            for roots in [["/"], [home], ["relative"]] {
                var after = before
                after.roots = roots
                #expect(throws: ConfigError.self) {
                    try ConfigStore.saveUserSettings(after, replacing: before, at: file)
                }
            }
            var negative = before
            negative.idleDays = -1
            #expect(throws: ConfigError.self) {
                try ConfigStore.saveUserSettings(negative, replacing: before, at: file)
            }
            #expect(try String(contentsOf: file, encoding: .utf8) == document)
        }
    }

    @Test func latestEntryOfEachOperationNewestFirst() {
        func entry(_ operation: String, _ outcome: HistoryEntry.Outcome) -> HistoryEntry {
            HistoryEntry(
                date: Date(), operationID: operation, planID: "p", ruleID: "r", path: "/x/\(operation)",
                action: .delete, size: 1, outcome: outcome)
        }
        let latest = HistoryStore.latestPerOperation(
            [entry("a", .started), entry("a", .deleted), entry("b", .started)])
        #expect(latest.map(\.operationID) == ["b", "a"])
        #expect(latest.map(\.outcome) == [.started, .deleted])
    }

    @Test func textShownIsTheSameEverywhere() {
        #expect(DisplayText.size(999) == "999 B")
        #expect(DisplayText.size(3_145_728) == "3,1 MB")
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        #expect(DisplayText.path(home + "/a\nb") == "~/a?b")
        #expect(DisplayText.printable("a\u{202E}b\u{2066}c\u{2028}d") == "a?b?c?d")
        #expect(DisplayText.printable("pasta 👩‍💻") == "pasta 👩‍💻")
    }
}
