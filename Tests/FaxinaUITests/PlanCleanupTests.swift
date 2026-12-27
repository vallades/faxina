import Foundation
import Testing

@testable import FaxinaCore
@testable import FaxinaUI

@MainActor @Suite struct PlanCleanupModelTests {
    @Test func onlyAScanThatSavesItsPlanRemovesTheOldOnes() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.project("app")
        var environment = box.environment
        // The dates that the disk keeps cannot be chosen.
        environment.plans.now = { Date().addingTimeInterval(100 * 86_400) }
        let folder = environment.plans.directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = (0..<25).map { String(format: "20200101-0000%02d-abcd", $0) }
        for id in old { try Data("x".utf8).write(to: folder.appendingPathComponent(id + ".json")) }
        try environment.suggestions.offer(old[0])
        func names() throws -> Set<String> { Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)) }

        let model = CleanupModel(environment: environment)
        // The scheduled one.
        await model.scan(keepsPlan: false)
        #expect(try names().count == 25)

        await model.scan()
        let plan = try #require(model.plan?.id)
        #expect(try names() == Set(([plan, old[0]] + old.suffix(19)).map { $0 + ".json" }))
        #expect(model.errorMessage == nil)
    }
}
