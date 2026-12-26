import Foundation
import Testing

@testable import FaxinaCore
@testable import FaxinaUI

@MainActor @Suite struct NetworkModelTests {
    private final class Answers: @unchecked Sendable {
        private let lock = NSLock()
        private var totals: [NetworkTotal?]
        private var flows: [[NetworkFlow]?]
        init(totals: [NetworkTotal?] = [], flows: [[NetworkFlow]?] = []) {
            self.totals = totals
            self.flows = flows
        }
        func nextTotal() -> NetworkTotal? { lock.withLock { totals.isEmpty ? nil : totals.removeFirst() } }
        func nextFlows() -> [NetworkFlow]? { lock.withLock { flows.isEmpty ? nil : flows.removeFirst() } }
    }

    private func model(_ answers: Answers) throws -> NetworkModel {
        var environment = try Sandbox().environment
        environment.monitor.networkTotal = { answers.nextTotal() }
        environment.monitor.networkFlows = { _ in answers.nextFlows() }
        environment.monitor.path = {
            [1: "/Aplicativos/Atlas.app/Contents/MacOS/Atlas", 2: "/Aplicativos/Atlas.app/Contents/Ajuda"][$0]
        }
        environment.monitor.openApps = {
            [OpenApp(pid: 1, startedAt: 1, path: "/Aplicativos/Atlas.app", name: "Navegador Atlas", canQuit: true)]
        }
        return NetworkModel(environment: environment)
    }

    private func flow(_ pid: Int32, _ received: UInt64, _ sent: UInt64) -> NetworkFlow {
        NetworkFlow(pid: pid, name: "p\(pid)", received: received, sent: sent)
    }

    @Test func addsTheHelpersAndWhatPassedSoFar() async throws {
        let model = try model(Answers(flows: [[flow(1, 500, 50), flow(2, 1000, 0), flow(9, 0, 5), flow(8, 0, 0)], [flow(1, 100, 0)]]))
        await model.readApps()
        var app = try #require(model.top(1, by: .received).first)
        #expect(app.name == "Navegador Atlas")
        #expect(app.rate == NetworkModel.Amount(received: 300, sent: 10))
        #expect(app.total == NetworkModel.Amount(received: 1500, sent: 50))
        // The name that `nettop` gives, when macOS says nothing else. Whoever used nothing is not listed.
        #expect(Set(model.apps.map(\.name)) == ["Navegador Atlas", "p9"])
        await model.readApps()
        app = try #require(model.top(1, by: .received).first)
        #expect(app.rate == NetworkModel.Amount(received: 20, sent: 0))
        #expect(app.total == NetworkModel.Amount(received: 1600, sent: 50))
        #expect(model.apps.first { $0.name == "p9" }?.rate == NetworkModel.Amount())
    }

    @Test func withoutAnAnswerThereIsNoSpeed() async throws {
        let model = try model(Answers(flows: [[flow(1, 500, 50)], nil]))
        #expect(await model.readApps())
        #expect(!(await model.readApps()))
        #expect(model.isMissingApps)
        // Not known, and not zero.
        #expect(try #require(model.apps.first).rate == nil)
        #expect(model.apps.first?.total.received == 500)
    }

    /// Each question is another program running for some seconds.
    @Test func shortLooksShareOneQuestion() async throws {
        let asked = Asked()
        var environment = try Sandbox().environment
        // It only ends when the test says so, however slow the Mac is.
        environment.monitor.networkFlows = { _ in
            asked.wait()
            return []
        }
        let model = NetworkModel(environment: environment)
        for _ in 0..<4 {
            let look = Task { await model.watch() }
            while asked.count == 0 { try await Task.sleep(for: .milliseconds(5)) }
            try await Task.sleep(for: .milliseconds(30))
            look.cancel()
            await look.value
        }
        #expect(asked.count == 1)
        asked.end()
    }

    private final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private let answer = DispatchSemaphore(value: 0)
        private var _count = 0
        var count: Int { lock.withLock { _count } }
        func wait() {
            lock.withLock { _count += 1 }
            answer.wait()
            answer.signal()
        }
        func end() { answer.signal() }
    }

    @Test func theSpeedNeedsTwoReadings() async throws {
        func total(_ received: UInt64) -> NetworkTotal {
            NetworkTotal(interfaces: ["en0": .init(received: received, sent: 0, packets: 1)])
        }
        let model = try model(Answers(totals: [total(1000), total(9000)]))
        await model.readTotal()
        #expect(model.rate == nil && !model.hasReadTotal)
        #expect(model.total?.received == 1000)
        try await Task.sleep(for: .milliseconds(20))
        await model.readTotal()
        #expect(try #require(model.rate).received > 0)
        #expect(model.history.count == 1)
        await model.readTotal()
        #expect(model.total == nil && model.rate == nil && model.hasReadTotal)
    }

    @Test func writesSpeedsAndCounts() {
        #expect(NetworkText.speed(7_000_000) == "7,0 MB/s")
        #expect(NetworkText.speed(0) == "0 B/s")
        #expect(NetworkText.count(17_600_000) == "17,6 milhões")
        #expect(NetworkText.count(1_000_000) == "1,0 milhão")
        #expect(NetworkText.count(4_200) == "4 mil")
        #expect(NetworkText.count(12) == "12")
    }
}
