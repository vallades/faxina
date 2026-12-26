import Foundation
import Testing

@testable import FaxinaCore
@testable import FaxinaUI

@MainActor @Suite struct MenuBarTests {
    private final class Saved: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Bool] = []
        func add(_ value: Bool) { lock.withLock { values.append(value) } }
        var all: [Bool] { lock.withLock { values } }
    }

    private func model(isOn: Bool, saved: Saved = Saved()) throws -> MenuBarModel {
        var environment = try Sandbox().environment
        environment.menuBar = MenuBarPreference(load: { isOn }, save: { saved.add($0) })
        let model = MenuBarModel(environment: environment)
        model.interval = .milliseconds(5)
        return model
    }

    /// Waits for the count to pass a number, or fails.
    private func wait(for count: () -> Int, above: Int) async throws {
        let limit = ContinuousClock.now + .seconds(120)
        while count() <= above {
            try #require(ContinuousClock.now < limit)
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test func remembersTheChoiceOnlyWhenItChanges() throws {
        let saved = Saved()
        let model = try model(isOn: true, saved: saved)
        var told: [Bool] = []
        model.onChange = { told.append($0) }
        model.isOn = true
        #expect(saved.all.isEmpty && told.isEmpty)
        model.isOn = false
        #expect(saved.all == [false] && told == [false])
    }

    @Test func refreshesOnlyWithTheIcon() async throws {
        let model = try model(isOn: true)
        var count = 0
        model.refresh = { count += 1 }
        // Not before the app has started.
        try await Task.sleep(for: .milliseconds(40))
        #expect(count == 0)
        model.start()
        try await wait(for: { count }, above: 2)
        model.isOn = false
        try await Task.sleep(for: .milliseconds(20))
        let last = count
        try await Task.sleep(for: .milliseconds(60))
        #expect(count == last)
        model.isOn = true
        try await wait(for: { count }, above: last)
        model.isOn = false
    }

    @Test func theIconKeepsTheRecordOfTheDay() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let state = AppState(environment: box.environment)
        await state.menuBar.refresh()
        #expect(state.disk.space?.free == 40_000_000)
        #expect(try box.environment.monitorHistory.days().count == 1)
        await state.menuBar.refresh()
        #expect(try box.environment.monitorHistory.days().count == 1)
    }

    @Test func theSpaceInTheBarNeverRoundsUp() {
        #expect(MenuBarText.free(40_999_999_999) == "40 GB")
        #expect(MenuBarText.free(999_999_999) == "999 MB")
        #expect(MenuBarText.free(1_290_000_000_000) == "1,2 TB")
        #expect(MenuBarText.free(0) == "0 MB")
        #expect(MenuBarText.free(-5) == "0 MB")
    }

    /// The first tab shows no app: the processes are read only when another one is opened.
    @Test func theTotalsAloneDoNotLookAtProcesses() async throws {
        let asked = Saved()
        var environment = try Sandbox().environment
        environment.monitor.processes = { _ in
            asked.add(true)
            return ProcessReading(time: 1, processes: [])
        }
        let model = MonitorModel(environment: environment)
        model.interval = .milliseconds(5)
        model.firstInterval = .milliseconds(5)
        let totals = Task { await model.watchTotals() }
        let limit = ContinuousClock.now + .seconds(120)
        while !model.hasReadTotals, ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.hasReadTotals && !model.hasRead && asked.all.isEmpty)
        let apps = Task { await model.watch() }
        try await wait(for: { asked.all.count }, above: 1)
        apps.cancel()
        totals.cancel()
        await apps.value
        await totals.value
    }

    /// The panel shows only the total on its first tab: asking about each app takes another program.
    @Test func theTotalAloneDoesNotAskAboutApps() async throws {
        let asked = Saved()
        var environment = try Sandbox().environment
        environment.monitor.networkFlows = { _ in
            asked.add(true)
            return []
        }
        environment.monitor.networkTotal = { NetworkTotal(interfaces: ["en0": .init(received: 1, sent: 1, packets: 1)]) }
        let model = NetworkModel(environment: environment)
        model.interval = .milliseconds(5)
        let task = Task { await model.watchTotal() }
        try await wait(for: { model.history.count }, above: 1)
        task.cancel()
        await task.value
        #expect(asked.all.isEmpty)
    }
}
