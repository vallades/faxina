import Foundation
import Testing

@testable import FaxinaCore

@Suite struct StorePlanTests {
    private func plan(id: String, createdAt: Date, changeTime: Date = Date()) -> Plan {
        let candidate = Candidate(
            id: "c1", ruleID: "node-modules", path: "/tmp/p/node_modules", projectPath: "/tmp/p",
            action: .delete, apparentSize: 20, realSize: 10, lastActivity: changeTime,
            howToRecreate: nil, reason: "motivo", risk: .low,
            identity: FileIdentity(device: 1, inode: UInt64.max, changeTime: changeTime))
        return Plan(
            id: id, createdAt: createdAt, roots: ["/tmp/p"], candidates: [candidate],
            skipped: [Skipped(path: "/tmp/q", reason: "recente")])
    }

    @Test func roundTripKeepsDatesExactly() throws {
        try withTemporaryDirectory { directory in
            let store = PlanStore(directory: directory.appendingPathComponent("plans"))
            // Nanosecond timestamps as `lstat` returns them, plus awkward fractions.
            let dates = [
                Date(timeIntervalSince1970: 1_750_000_000 + 0.123_456_789),
                Date(timeIntervalSince1970: 1_750_000_000 + 0.999_999_999),
                Date(timeIntervalSinceReferenceDate: 800_000_000),
                Date(timeIntervalSince1970: 0.5),
                Date(),
            ]
            for (index, date) in dates.enumerated() {
                let original = plan(id: "p\(index)", createdAt: date, changeTime: date)
                try store.save(original)
                #expect(try store.load(original.id) == original)
            }
        }
    }

    @Test func datesAreISO8601() {
        #expect(PlanDate.string(from: Date(timeIntervalSinceReferenceDate: 0.5)) == "2001-01-01T00:00:00.500000000Z")
        #expect(PlanDate.date(from: "2001-01-01T00:00:01Z") == Date(timeIntervalSinceReferenceDate: 1))
        #expect(PlanDate.date(from: "ontem") == nil)
    }

    @Test func theOriginIsKeptAndMayBeMissing() throws {
        try withTemporaryDirectory { directory in
            let store = PlanStore(directory: directory)
            var one = plan(id: "20260101-000000-abcd", createdAt: Date())
            let url = try store.save(one)
            // As plans were before.
            #expect(try !String(contentsOf: url, encoding: .utf8).contains("origin"))
            #expect(try store.load(id: one.id).origin == nil)
            one.origin = Plan.assistantOrigin
            try store.save(one)
            #expect(try store.load(id: one.id) == one)
        }
    }

    @Test func aNewPlanNeverTakesThePlaceOfAnother() throws {
        try withTemporaryDirectory { directory in
            let store = PlanStore(directory: directory.appendingPathComponent("plans"))
            let first = plan(id: "20260101-000000-abcd", createdAt: Date())
            #expect(try store.saveNew(first).id == first.id)
            let second = try store.saveNew(first)
            #expect(second.id != first.id)
            #expect(try store.load(id: second.id) == second)
            #expect(try store.load(id: first.id) == first)
            #expect(try FileManager.default.contentsOfDirectory(atPath: store.directory.path).count == 2)
        }
    }

    @Test func savesPrivatelyUnderTheID() throws {
        try withTemporaryDirectory { directory in
            let store = PlanStore(directory: directory.appendingPathComponent("plans"))
            let url = try store.save(plan(id: "abc", createdAt: Date()))
            #expect(url.lastPathComponent == "abc.json")
            #expect(try FileManager.default.contentsOfDirectory(atPath: store.directory.path) == ["abc.json"])
            let attributes = try FileManager.default.attributesOfItem(atPath: store.directory.path)
            #expect(attributes[.posixPermissions] as? Int == 0o700)
            #expect(throws: PlanStoreError.invalidID("../x")) {
                try store.save(plan(id: "../x", createdAt: Date()))
            }
        }
    }

    @Test func saveFailureIsReportedInPortuguese() throws {
        try withTemporaryDirectory { directory in
            let file = directory.appendingPathComponent("not-a-folder")
            try write("x", to: file)
            let store = PlanStore(directory: file)
            let error = #expect(throws: PlanStoreError.self) {
                try store.save(plan(id: "abc", createdAt: Date()))
            }
            #expect(error?.errorDescription?.hasPrefix("Não foi possível salvar o plano") == true)
        }
    }

    @Test func nilLoadsNewestByCreationDate() throws {
        try withTemporaryDirectory { directory in
            let store = PlanStore(directory: directory)
            try store.save(plan(id: "new", createdAt: Date(timeIntervalSince1970: 2000)))
            // Written last, but older.
            try store.save(plan(id: "old", createdAt: Date(timeIntervalSince1970: 1000)))
            try write("lixo", to: directory.appendingPathComponent("junk.json"))
            #expect(try store.load(nil).id == "new")
        }
    }

    @Test func loadsByPath() throws {
        try withTemporaryDirectory { directory in
            let url = try PlanStore(directory: directory).save(plan(id: "abc", createdAt: Date()))
            let other = PlanStore(directory: directory.appendingPathComponent("elsewhere"))
            #expect(try other.load(url.path).id == "abc")
        }
    }

    @Test func errors() throws {
        try withTemporaryDirectory { directory in
            let empty = PlanStore(directory: directory.appendingPathComponent("none"))
            #expect(throws: PlanStoreError.noPlans(empty.directory.path)) { try empty.load(nil) }
            #expect(throws: PlanStoreError.notFound("nada")) { try empty.load("nada") }

            let store = PlanStore(directory: directory)
            try write("{", to: directory.appendingPathComponent("broken.json"))
            #expect(throws: PlanStoreError.self) { try store.load("broken") }

            var future = plan(id: "future", createdAt: Date())
            future.version = Plan.currentVersion + 1
            try store.save(future)
            #expect(throws: PlanStoreError.unsupportedVersion(future.version)) { try store.load("future") }
        }
    }
}
