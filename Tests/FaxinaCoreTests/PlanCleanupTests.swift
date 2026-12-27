import Foundation
import Testing

@testable import FaxinaCore

@Suite struct PlanCleanupTests {
    /// The dates that the disk keeps cannot be chosen, so it is today that moves.
    private let later = Date().addingTimeInterval(100 * 86_400)

    private func id(daysAgo days: Double, _ number: Int = 0) -> String {
        DependencyScanner.planID(at: later.addingTimeInterval(-days * 86_400)).prefix(15) + String(format: "-%04x", number)
    }

    private func names(_ store: PlanStore) throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: store.directory.path))
    }

    private func with(_ body: (PlanStore) throws -> Void) throws {
        try withTemporaryDirectory { directory in
            let store = PlanStore(directory: directory.appendingPathComponent("plans"))
            try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
            try body(store)
        }
    }

    private func add(_ name: String, to store: PlanStore) throws {
        try write("x", to: store.directory.appendingPathComponent(name))
    }

    /// Enough of them for the others not to be among the newest.
    private func addNewest(_ count: Int = PlanStore.alwaysKept, to store: PlanStore) throws -> Set<String> {
        let names = (0..<count).map { id(daysAgo: 1, $0) + ".json" }
        for name in names { try add(name, to: store) }
        return Set(names)
    }

    @Test func onlyTheOldOnesGo() throws {
        try with { store in
            let kept = try addNewest(to: store)
            let recent = id(daysAgo: 29) + ".json"
            for name in [recent, id(daysAgo: 31) + ".json", id(daysAgo: 95) + ".json"] { try add(name, to: store) }
            #expect(store.removeOld(now: later) == 2)
            #expect(try names(store) == kept.union([recent]))
            #expect(store.removeOld(now: later) == 0)
        }
    }

    @Test func theNewestStayHoweverOld() throws {
        try with { store in
            for number in 0..<25 { try add(id(daysAgo: 60 + Double(number)) + ".json", to: store) }
            #expect(store.removeOld(now: later) == 5)
            #expect(try names(store) == Set((0..<20).map { id(daysAgo: 60 + Double($0)) + ".json" }))
        }
    }

    /// The name says it is old, but the file was put there a moment ago.
    @Test func aFileThatIsNotOldStays() throws {
        try with { store in
            var kept = try addNewest(to: store)
            kept.insert("20200101-000000-abcd.json")
            try add("20200101-000000-abcd.json", to: store)
            #expect(store.removeOld() == 0)
            let file = store.directory.appendingPathComponent("20200101-000000-abcd.json")
            // The date that anyone can set.
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 0)], ofItemAtPath: file.path)
            #expect(store.removeOld() == 0)
            #expect(try names(store) == kept)
        }
    }

    @Test func whatIsNotAPlanOfFaxinaStays() throws {
        try with { store in
            var kept = try addNewest(to: store)
            let old = id(daysAgo: 60)
            let others = [
                "anotacoes.json", "abc.json", old, old + ".json.bak", old + ".JSON", "." + old + ".json", old.uppercased() + "Z.json",
                old + "0.json", "copia " + old + ".json", ".DS_Store",
            ]
            for name in others { try add(name, to: store) }

            let outside = store.directory.deletingLastPathComponent().appendingPathComponent("fora")
            try write("meu", to: outside)
            let (link, hard, folder) = (id(daysAgo: 61) + ".json", id(daysAgo: 62) + ".json", id(daysAgo: 63) + ".json")
            try FileManager.default.createSymbolicLink(at: store.directory.appendingPathComponent(link), withDestinationURL: outside)
            try FileManager.default.linkItem(at: outside, to: store.directory.appendingPathComponent(hard))
            try FileManager.default.createDirectory(at: store.directory.appendingPathComponent(folder), withIntermediateDirectories: true)

            #expect(store.removeOld(now: later) == 0)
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
            #expect(PlanStore(directory: link).removeOld(now: later) == 0)
            let around = root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + "-atalho")
            try FileManager.default.createSymbolicLink(at: around, withDestinationURL: root)
            defer { try? FileManager.default.removeItem(at: around) }
            #expect(PlanStore(directory: around.appendingPathComponent("plans")).removeOld(now: later) == 0)
            #expect(try names(store) == before)
            #expect(store.removeOld(now: later) == 1)
        }
    }

    @Test func aFolderThatIsNotThere() throws {
        try withTemporaryDirectory { directory in
            #expect(PlanStore(directory: directory.appendingPathComponent("a/plans")).removeOld() == 0)
            let left = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            #expect(left.isEmpty)
        }
    }
}
