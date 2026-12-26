import FaxinaCore
import Foundation
import Testing

@testable import FaxinaUI

@MainActor @Suite struct SuggestionTests {
    /// As the server for assistants does.
    private func suggest(_ box: Sandbox, _ change: (inout Plan) -> Void = { _ in }) async throws -> Plan {
        let environment = box.environment
        try environment.assistants.setEnabled(true)
        var plan = try await DependencyScanner(config: environment.scanConfig()).scan()
        plan.id = DependencyScanner.planID(at: Date())
        plan.origin = Plan.assistantOrigin
        plan.skipped = []
        change(&plan)
        try environment.plans.save(plan)
        try environment.suggestions.offer(plan.id)
        return plan
    }

    @Test func reviewingMarksOnlyThePlan() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        for name in ["um", "dois", "tres"] { try box.project(name) }
        try box.looseProject("solto")
        let plan = try await suggest(box) { $0.candidates.removeAll { $0.path.contains("tres") } }
        let model = CleanupModel(environment: box.environment)
        await model.readSuggestion()
        #expect(model.suggestion?.count == 3)

        // Since then: one is gone and another was made again.
        try FileManager.default.removeItem(at: box.url("work/dois/node_modules"))
        try FileManager.default.moveItem(at: box.url("work/um/node_modules"), to: box.url("work/um/antiga"))
        try box.file("work/um/node_modules/dependency/index.js")
        await model.followSuggestion()

        // What it did not choose is in the list, not marked.
        #expect(model.plan?.candidates.contains { $0.path.contains("tres") } == true)
        #expect(model.selectedCandidates.map(\.path) == [box.url("work/solto/node_modules").path])
        #expect(model.followed == .init(id: plan.id, marked: 1, gone: 2))
        #expect(model.plan?.origin == nil)
        #expect(box.exists("work/solto/node_modules/dependency/index.js"))
        // A search with a choice of its own is not made again by itself.
        #expect(model.isEdited)

        await model.review()
        await model.confirm()
        #expect(!box.exists("work/solto/node_modules"))
        #expect(box.exists("work/tres/node_modules"))
        #expect(box.exists("work/um/node_modules"))
        await model.readSuggestion()
        #expect(model.suggestion == nil)
    }

    @Test func aPlanAddsNothingToTheList() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.project("um")
        try box.file("work/fotos/ferias.jpg")
        _ = try await suggest(box) { plan in
            var other = plan.candidates[0]
            other.path = box.url("work/fotos").path
            var ruled = plan.candidates[0]
            ruled.ruleID = "outra"
            plan.candidates = [other, ruled]
        }
        let model = CleanupModel(environment: box.environment)
        await model.readSuggestion()
        await model.followSuggestion()
        #expect(model.plan?.candidates.map(\.path) == [box.url("work/um/node_modules").path])
        #expect(model.selectedCandidates.isEmpty)
        #expect(model.followed?.marked == 0)
        #expect(model.followed?.gone == 2)
    }

    @Test func onlyAPlanOfAnAssistantWithTheAccessOn() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.project("um")
        let plan = try await suggest(box)
        let environment = box.environment
        let model = CleanupModel(environment: environment)
        await model.readSuggestion()
        #expect(model.suggestion?.id == plan.id)

        try environment.assistants.setEnabled(false)
        await model.readSuggestion()
        #expect(model.suggestion == nil)
        try environment.assistants.setEnabled(true)

        // One that a search saved, a path, and nothing.
        _ = try await suggest(box) { $0.origin = nil }
        await model.readSuggestion()
        #expect(model.suggestion == nil)
        try environment.suggestions.offer(environment.plans.directory.appendingPathComponent(plan.id + ".json").path)
        await model.readSuggestion()
        #expect(model.suggestion == nil)

        // Nothing left of it.
        try environment.suggestions.offer(plan.id)
        try FileManager.default.removeItem(at: box.url("work/um/node_modules"))
        await model.readSuggestion()
        #expect(model.suggestion == nil)
    }

    @Test func dismissingLeavesANewerOne() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.project("um")
        _ = try await suggest(box)
        let model = CleanupModel(environment: box.environment)
        await model.readSuggestion()
        let newer = try await suggest(box)
        model.dismissSuggestion()
        await model.readSuggestion()
        #expect(model.suggestion?.id == newer.id)
        model.dismissSuggestion()
        await model.readSuggestion()
        #expect(model.suggestion == nil)
        #expect(box.exists("work/um/node_modules"))
    }

    /// The search that Rever began may end long after another one: `git` waits for a file here.
    @Test func anOldReviewDoesNotChangeANewChoice() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.project("lento")
        _ = try await suggest(box)
        try FileManager.default.createDirectory(at: box.url("outra"), withIntermediateDirectories: true)
        for name in ["um", "dois"] {
            try box.project(name)
            try FileManager.default.moveItem(at: box.url("work/" + name), to: box.url("outra/" + name))
        }
        let pipe = box.url("work/lento/.gitignore")
        try FileManager.default.removeItem(at: pipe)
        try #require(mkfifo(pipe.path, 0o600) == 0)
        var environment = box.environment
        let config = try environment.scanConfig()
        let roots = Roots([box.url("work").path])
        environment.scanConfig = {
            var config = config
            config.roots = roots.paths
            return config
        }
        let model = CleanupModel(environment: environment)
        await model.readSuggestion()
        let old = Task { await model.followSuggestion() }
        try await eventually { model.phase == .scanning }
        // `git` stops at the file until someone opens it for writing.
        var waiting: Int32?
        try await eventually {
            let now = gitInside("lento")
            defer { waiting = now }
            return now != nil && now == waiting
        }

        roots.paths = [box.url("outra").path]
        model.reset()
        await model.scan()
        let chosen = try #require(model.plan?.candidates.first { $0.path.contains("dois") })
        model.set(model.plan!.candidates, selected: false)
        model.set([chosen], selected: true)
        let release = Task.detached {
            while !Task.isCancelled {
                let end = open(pipe.path, O_WRONLY | O_NONBLOCK)
                try? await Task.sleep(for: .milliseconds(20))
                if end >= 0 { close(end) }
            }
        }
        await old.value
        release.cancel()
        #expect(model.selectedCandidates.map(\.path) == [chosen.path])
        #expect(model.followed == nil)
    }

    /// A program started by the tests that is in a folder with this name.
    private func gitInside(_ name: String) -> Int32? {
        var pids = [Int32](repeating: 0, count: 256)
        let count = proc_listchildpids(getpid(), &pids, Int32(MemoryLayout<Int32>.size * pids.count))
        return pids.prefix(Int(max(count, 0))).first { pid in
            var info = proc_vnodepathinfo()
            let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return false }
            let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            return path.hasSuffix("/" + name)
        }
    }

    private final class Roots: @unchecked Sendable {
        private let lock = NSLock()
        private var value: [String]
        init(_ value: [String]) { self.value = value }
        var paths: [String] {
            get { lock.withLock { value } }
            set { lock.withLock { value = newValue } }
        }
    }

    @Test func aPlanThatCameMeanwhileIsNotTheOneFollowed() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.project("um")
        _ = try await suggest(box)
        let model = CleanupModel(environment: box.environment)
        await model.readSuggestion()
        let newer = try await suggest(box)
        await model.followSuggestion()
        // Told instead, so that the numbers seen are those of what is reviewed.
        #expect(model.followed == nil)
        #expect(model.phase == .idle)
        #expect(model.suggestion?.id == newer.id)
    }

    /// A plan is a file, and anyone may write in it.
    @Test func numbersOfAChangedPlan() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.project("um")
        try box.project("dois")
        var plan = try await suggest(box) { plan in
            for index in plan.candidates.indices { plan.candidates[index].realSize = .max }
            plan.candidates += plan.candidates
        }
        let model = CleanupModel(environment: box.environment)
        await model.readSuggestion()
        #expect(model.suggestion == .init(id: plan.id, count: 2, size: .max))
        // Read again when the file changes.
        plan.candidates = [plan.candidates[0]]
        plan.candidates[0].realSize = 5
        try box.environment.plans.save(plan)
        await model.readSuggestion()
        #expect(model.suggestion == .init(id: plan.id, count: 1, size: 5))
        await model.followSuggestion()
        #expect(model.followed == .init(id: plan.id, marked: 1, gone: 0))
        model.reset()
        #expect(model.followed == nil)
    }

    @Test func whatTheCardSays() {
        let none = CleanupModel.Followed(id: "a", marked: 0, gone: 2)
        #expect(!SuggestionCard.detail(none).contains("Confira"))
        #expect(SuggestionCard.detail(.init(id: "a", marked: 1, gone: 0)) == "Confira a lista: dá para mudar o que está marcado.")
    }

    @Test func aNewSearchForgetsThePlan() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.project("um")
        _ = try await suggest(box)
        let model = CleanupModel(environment: box.environment)
        await model.readSuggestion()
        await model.followSuggestion()
        #expect(model.followed != nil)
        await model.scan()
        #expect(model.followed == nil)
    }
}

@MainActor @Suite struct AssistantsModelTests {
    @Test func comesOffAndCanBeTurnedOn() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let environment = box.environment
        let model = AssistantsModel(environment: environment)
        model.load()
        #expect(!model.isOn)
        #expect(!box.exists("home/.faxina/assistants.json"))
        model.setOn(true)
        #expect(model.isOn)
        #expect(try environment.assistants.isEnabled())
        // Turned off in the terminal.
        try environment.assistants.setEnabled(false)
        model.load()
        #expect(!model.isOn)
    }

    @Test func aLinkInItsPlaceIsNotWritten() throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.file("home/outro", "meu")
        try box.file("home/.faxina/x")
        try FileManager.default.createSymbolicLink(
            at: box.url("home/.faxina/assistants.json"), withDestinationURL: box.url("home/outro"))
        let model = AssistantsModel(environment: box.environment)
        model.setOn(true)
        #expect(!model.isOn)
        #expect(model.errorMessage != nil)
        #expect(try String(contentsOf: box.url("home/outro"), encoding: .utf8) == "meu")
        // Told once, and not after it is over.
        model.errorMessage = nil
        model.load()
        #expect(model.errorMessage == nil)
        model.setOn(true)
        try FileManager.default.removeItem(at: box.url("home/.faxina/assistants.json"))
        model.load()
        #expect(model.errorMessage == nil)
    }

    @Test func theCommandIsOneWordForTheShell() throws {
        let box = try Sandbox()
        defer { box.remove() }
        var environment = box.environment
        environment.commandLine = { URL(fileURLWithPath: "/Apps da Ana/D'Ávila $(x)/faxina") }
        #expect(
            AssistantsModel(environment: environment).command
                == #"claude mcp add --scope user faxina -- '/Apps da Ana/D'\''Ávila $(x)/faxina' mcp"#)
        // Looks like another letter, and still ends the text for a shell.
        #expect(AssistantsModel.quoted("a'\u{301}b") == "'a'\\''\u{301}b'")
        environment.commandLine = { nil }
        #expect(AssistantsModel(environment: environment).command == nil)
    }
}
