import Foundation
import Testing

@testable import FaxinaCore

@Suite struct PlanCleanupTests {
    /// The dates that the disk keeps cannot be chosen, so it is today that moves.
    private let later = Date().addingTimeInterval(100 * 86_400)

    private func id(daysAgo days: Double, _ number: Int = 0) -> String {
        DependencyScanner.planID(at: later.addingTimeInterval(-days * 86_400)).prefix(15) + String(format: "-%04x", number)
    }

    private func waiting(_ store: PlanStore) -> SuggestionStore {
        SuggestionStore(fileURL: store.directory.deletingLastPathComponent().appendingPathComponent("suggestion.json"))
    }

    private func remove(from store: PlanStore) -> Int { store.removeOld(waiting: waiting(store)) }

    private func now(_ store: PlanStore) -> PlanStore { PlanStore(directory: store.directory) }

    private func moved(_ store: PlanStore, to directory: URL) -> PlanStore {
        var other = PlanStore(directory: directory)
        other.now = store.now
        return other
    }

    private func names(_ store: PlanStore) throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: store.directory.path))
    }

    private func with(_ body: (PlanStore) throws -> Void) throws {
        try withTemporaryDirectory { directory in
            var store = PlanStore(directory: directory.appendingPathComponent("plans"))
            store.now = { [later] in later }
            try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
            try body(store)
        }
    }

    private func add(_ name: String, to store: PlanStore) throws {
        try write("x", to: store.directory.appendingPathComponent(name))
    }

    /// Enough of them for the others not to be among the newest.
    private func addNewest(daysAgo days: Double = 1, to store: PlanStore) throws -> Set<String> {
        let names = (0..<PlanStore.alwaysKept).map { id(daysAgo: days, $0) + ".json" }
        for name in names { try add(name, to: store) }
        return Set(names)
    }

    @Test func onlyTheOldOnesGo() throws {
        try with { store in
            let kept = try addNewest(to: store)
            let recent = id(daysAgo: 29) + ".json"
            for name in [recent, id(daysAgo: 31) + ".json", id(daysAgo: 95) + ".json"] { try add(name, to: store) }
            #expect(remove(from: store) == 2)
            #expect(try names(store) == kept.union([recent]))
            #expect(remove(from: store) == 0)
        }
    }

    @Test func theNewestStayHoweverOld() throws {
        try with { store in
            for number in 0..<25 { try add(id(daysAgo: 60 + Double(number)) + ".json", to: store) }
            #expect(remove(from: store) == 5)
            #expect(try names(store) == Set((0..<20).map { id(daysAgo: 60 + Double($0)) + ".json" }))
        }
    }

    /// The name says it is old, but the file was put there a moment ago.
    @Test func aFileThatIsNotOldStays() throws {
        try with { store in
            var kept = try addNewest(daysAgo: 101, to: store)
            kept.insert("20200101-000000-abcd.json")
            try add("20200101-000000-abcd.json", to: store)
            #expect(remove(from: now(store)) == 0)
            let file = store.directory.appendingPathComponent("20200101-000000-abcd.json")
            // The date that anyone can set.
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 0)], ofItemAtPath: file.path)
            #expect(remove(from: now(store)) == 0)
            #expect(try names(store) == kept)
        }
    }

    @Test func whatIsNotAPlanOfFaxinaStays() throws {
        try with { store in
            var kept = try addNewest(to: store)
            let old = id(daysAgo: 60)
            let others = [
                "anotacoes.json", "abc.json", old, old + ".json.bak", old + ".JSON", "." + old + ".json", old.uppercased() + "Z.json",
                old + "0.json", "20261399-996199-ffff.json", "00000000-000000-0000.json", "copia " + old + ".json", ".DS_Store",
            ]
            for name in others { try add(name, to: store) }

            let outside = store.directory.deletingLastPathComponent().appendingPathComponent("fora")
            try write("meu", to: outside)
            let (link, hard, folder) = (id(daysAgo: 61) + ".json", id(daysAgo: 62) + ".json", id(daysAgo: 63) + ".json")
            // Not the one with two names, which would be left alone for that alone.
            let single = outside.deletingLastPathComponent().appendingPathComponent("outro")
            try write("meu", to: single)
            try FileManager.default.createSymbolicLink(at: store.directory.appendingPathComponent(link), withDestinationURL: single)
            try FileManager.default.linkItem(at: outside, to: store.directory.appendingPathComponent(hard))
            try FileManager.default.createDirectory(at: store.directory.appendingPathComponent(folder), withIntermediateDirectories: true)

            #expect(remove(from: store) == 0)
            kept.formUnion(others + [link, hard, folder])
            #expect(try names(store) == kept)
            #expect(try String(contentsOf: outside, encoding: .utf8) == "meu")
        }
    }

    @Test func nothingGoesThroughALink() throws {
        try with { store in
            _ = try addNewest(to: store)
            try add(id(daysAgo: 60) + ".json", to: store)
            let before = try names(store)
            let root = store.directory.deletingLastPathComponent()
            let link = root.appendingPathComponent("atalho")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: store.directory)
            #expect(remove(from: moved(store, to: link)) == 0)
            let around = root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + "-atalho")
            try FileManager.default.createSymbolicLink(at: around, withDestinationURL: root)
            defer { try? FileManager.default.removeItem(at: around) }
            #expect(remove(from: moved(store, to: around.appendingPathComponent("plans"))) == 0)
            #expect(try names(store) == before)
            #expect(remove(from: store) == 1)
        }
    }

    /// The date of the content may be set to later than any other.
    @Test func whatWasChangedLatelyStays() throws {
        try with { store in
            _ = try addNewest(to: store)
            let name = id(daysAgo: 60) + ".json"
            try add(name, to: store)
            let file = store.directory.appendingPathComponent(name).path
            try FileManager.default.setAttributes([.modificationDate: later.addingTimeInterval(-86_400)], ofItemAtPath: file)
            #expect(remove(from: store) == 0)
            try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file)
            #expect(remove(from: store) == 1)
        }
    }

    /// Neither the names of a clock that was ahead nor what is not a file count as newest.
    @Test func onlyRealPlansTakeThePlaces() throws {
        try with { store in
            for number in 0..<20 {
                try add(id(daysAgo: -10, number) + ".json", to: store)
                try FileManager.default.createDirectory(
                    at: store.directory.appendingPathComponent(id(daysAgo: 2, number) + ".json"), withIntermediateDirectories: true)
            }
            for number in 0..<PlanStore.alwaysKept { try add(id(daysAgo: 60, number) + ".json", to: store) }
            #expect(remove(from: store) == 0)
            try add(id(daysAgo: 70) + ".json", to: store)
            #expect(remove(from: store) == 1)
        }
    }

    @Test func theOneAnAssistantSuggestedWaits() throws {
        try with { store in
            _ = try addNewest(to: store)
            let plan = id(daysAgo: 60)
            try add(plan + ".json", to: store)
            try waiting(store).offer(plan)
            #expect(remove(from: store) == 0)
            try waiting(store).dismiss(plan)
            #expect(remove(from: store) == 1)
        }
    }

    @Test func aFolderThatIsNotThere() throws {
        try withTemporaryDirectory { directory in
            #expect(remove(from: PlanStore(directory: directory.appendingPathComponent("a/plans"))) == 0)
            let left = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            #expect(left.isEmpty)
        }
    }
}
