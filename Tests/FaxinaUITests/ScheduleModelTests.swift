import Foundation
import Testing

@testable import FaxinaCore
@testable import FaxinaUI

@MainActor @Suite struct ScheduleModelTests {
    private final class Box<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var _value: Value
        init(_ value: Value) { _value = value }
        var value: Value {
            get { lock.withLock { _value } }
            set { lock.withLock { _value = newValue } }
        }
    }

    private final class Setup {
        let box: Sandbox
        let saved: Box<SchedulePreference.Saved>
        let isPluggedIn = Box(true)
        let isInUse = Box(false)
        let environment: AppEnvironment
        let state: AppState
        /// A Tuesday, at noon.
        let clock = Box(Calendar.current.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 12))!)
        @MainActor var model: ScheduleModel { state.schedule }

        @MainActor init(hasScanned: Bool = true, isOn: Bool = true) throws {
            box = try Sandbox()
            var first = SchedulePreference.Saved()
            first.hasScanned = hasScanned
            first.schedule.isDaily = true
            first.schedule.isOn = isOn
            first.schedule.since = clock.value
            saved = Box(first)
            var environment = box.environment
            environment.schedulePreference = SchedulePreference(
                load: { [saved] in saved.value }, save: { [saved] in saved.value = $0 })
            environment.monitor.charge = { [isPluggedIn] in
                BatteryCharge(percent: 50, isCharging: false, isPluggedIn: isPluggedIn.value, minutesLeft: nil)
            }
            environment.isInUse = { [isInUse] in isInUse.value }
            self.environment = environment
            state = AppState(environment: environment)
            state.showingOnboarding = false
            state.schedule.now = { [clock] in clock.value }
        }
        deinit { box.remove() }

        /// One round, and the scan it may have started. Says whether it did.
        @MainActor func round(after seconds: TimeInterval) async -> Bool {
            clock.value += seconds
            await model.check()
            guard let running = model.running else { return false }
            await running.value
            return true
        }
    }

    private static let day: TimeInterval = 86_400

    @Test func needsAWholeScanWithThePersonThere() async throws {
        let mac = try Setup(hasScanned: false, isOn: false)
        mac.model.setOn(true)
        #expect(!mac.model.schedule.isOn)
        let scan = Task { await mac.state.smart.scan() }
        while !mac.state.smart.isScanning { await Task.yield() }
        mac.state.smart.cancel()
        await scan.value
        #expect(!mac.model.canTurnOn)
        await mac.state.smart.scan()
        #expect(mac.model.canTurnOn && mac.saved.value.hasScanned && mac.model.unseen == nil)
        mac.model.setOn(true)
        #expect(mac.saved.value.schedule.isOn && mac.saved.value.schedule.since == mac.clock.value)
        // The time that already passed today is not owed.
        #expect(!(await mac.round(after: 60)))
        #expect(await mac.round(after: Self.day))
    }

    @Test func runsOnceAndRemembersIt() async throws {
        let mac = try Setup()
        #expect(!(await mac.round(after: 60)))
        // Asleep for days.
        #expect(await mac.round(after: 5 * Self.day))
        #expect(mac.model.unseen == mac.clock.value && mac.state.waitingCount == mac.state.alerts.visible.count + 1)
        #expect(mac.saved.value.schedule.since == mac.clock.value)
        #expect(!(await mac.round(after: 60)))
        let again = AppState(environment: mac.environment)
        again.schedule.now = { [clock = mac.clock] in clock.value }
        await again.schedule.check()
        #expect(again.schedule.running == nil && again.schedule.schedule.isOn)
    }

    @Test func waitsForThePlugForARemovalAndForWhoIsUsingIt() async throws {
        let mac = try Setup()
        mac.isPluggedIn.value = false
        #expect(!(await mac.round(after: Self.day)))
        mac.isPluggedIn.value = true
        mac.isInUse.value = true
        #expect(!(await mac.round(after: 60)))
        mac.isInUse.value = false
        mac.state.showingOnboarding = true
        #expect(!(await mac.round(after: 60)))
        mac.state.showingOnboarding = false
        #expect(await mac.round(after: 60))

        let other = try Setup()
        other.isPluggedIn.value = false
        other.model.schedule.onlyPluggedIn = false
        #expect(await other.round(after: Self.day))
    }

    @Test func aClockThatWasAheadDoesNotHoldIt() async throws {
        let mac = try Setup()
        mac.model.schedule.since = mac.clock.value + 400 * Self.day
        #expect(!(await mac.round(after: 60)))
        #expect(await mac.round(after: Self.day))
    }

    @Test func leavesDuplicatesOutAndSaysSo() async throws {
        let mac = try Setup()
        #expect(await mac.round(after: Self.day))
        #expect(mac.state.smart.status(of: .duplicates) == .leftOut)
        #expect(mac.state.duplicates.phase == .idle)
        #expect(SmartText.value(.leftOut) == "Fora da agenda")
        guard case .results = mac.state.smart.phase else { return #expect(Bool(false)) }
        // The next one, asked for, looks at everything.
        await mac.state.smart.scan()
        #expect(mac.state.smart.status(of: .duplicates) != .leftOut && mac.model.unseen == nil)
    }

    @Test func seeingItIsEnough() async throws {
        let mac = try Setup()
        #expect(await mac.round(after: Self.day))
        mac.model.markSeen()
        #expect(mac.model.unseen == nil && mac.state.waitingCount == mac.state.alerts.visible.count)
        guard case .results = mac.state.smart.phase else { return #expect(Bool(false)) }
    }

    @Test func onlyReads() async throws {
        let mac = try Setup()
        try mac.box.project("app")
        try mac.box.looseProject("solto")
        try mac.box.file("home/Library/Caches/Firefox/Profiles/a/cache2/data", String(repeating: "x", count: 100_000))
        try mac.box.file("home/Docs/one.bin", String(repeating: "x", count: 100_000))
        try mac.box.file("home/.Trash/old.bin")
        let before = try Self.everything(in: mac.box.root)
        #expect(await mac.round(after: Self.day))
        #expect(mac.state.smart.total > 0)
        let after = try Self.everything(in: mac.box.root)
        let changed = Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }.sorted()
        #expect(changed == [])
    }

    /// Every path, with its size and dates.
    private static func everything(in root: URL) throws -> [String: String] {
        var found: [String: String] = [:]
        let files = FileManager.default
        for path in try files.subpathsOfDirectory(atPath: root.path) {
            let attributes = try files.attributesOfItem(atPath: root.appendingPathComponent(path).path)
            found[path] = "\(attributes[.size] ?? "") \(attributes[.modificationDate] ?? "") \(attributes[.systemFileNumber] ?? "")"
        }
        return found
    }

    @Test func choicesOnTheScreensAreKept() async throws {
        let mac = try Setup()
        try mac.box.project("app")
        await mac.state.cleanup.scan()
        let candidate = try #require(mac.state.cleanup.plan?.candidates.first)
        let wasSelected = mac.state.cleanup.selection.contains(candidate.path)
        mac.state.cleanup.set([candidate], selected: !wasSelected)
        let selected = mac.state.cleanup.selection
        let plan = mac.state.cleanup.plan?.createdAt
        #expect(await mac.round(after: Self.day))
        #expect(mac.state.cleanup.selection == selected && mac.state.cleanup.plan?.createdAt == plan)
    }

    @Test func tellsOnlyWhenThereIsSomethingAndNobodySaw() async throws {
        let mac = try Setup()
        #expect(await mac.round(after: Self.day))
        #expect(mac.state.smart.total == 0 && mac.state.notices.finishedScan() == nil)
        try mac.box.project("app")
        #expect(await mac.round(after: Self.day))
        #expect(mac.state.notices.finishedScan() == mac.model.unseen && mac.model.unseen != nil)
        mac.model.markSeen()
        #expect(mac.state.notices.finishedScan() == nil)
        #expect(NoticesModel.screen(for: NoticeText.notice([], hasScan: true).id) == .smartScan)
        #expect(NoticeText.notice([.disk], hasScan: true).id == NoticesModel.together)
    }
}

@MainActor @Suite struct LoginItemModelTests {
    private final class System: @unchecked Sendable {
        struct Refused: Error {}
        private let lock = NSLock()
        private var _status = LoginItem.Status.off
        var refuses = false
        /// What macOS says after it accepts.
        var result = LoginItem.Status.on
        var status: LoginItem.Status {
            get { lock.withLock { _status } }
            set { lock.withLock { _status = newValue } }
        }
        var item: LoginItem {
            LoginItem(
                status: { self.status },
                set: { isOn in
                    if self.refuses { throw Refused() }
                    self.status = isOn ? self.result : .off
                }, openSettings: {})
        }
    }

    private func model(_ system: System) throws -> LoginItemModel {
        var environment = try Sandbox().environment
        environment.loginItem = system.item
        return LoginItemModel(environment: environment)
    }

    @Test func showsWhatMacOSSays() async throws {
        let system = System()
        let model = try model(system)
        await model.setOn(true)
        #expect(model.status == .on && !model.hasFailed)
        // Turned off outside the app.
        system.status = .blocked
        await model.read()
        #expect(model.status == .blocked)
        await model.setOn(false)
        #expect(model.status == .off && !model.hasFailed)
    }

    @Test func aRefusalIsSaidUntilItIsSolved() async throws {
        let system = System()
        system.refuses = true
        let model = try model(system)
        await model.setOn(true)
        #expect(model.status == .off && model.hasFailed)
        // Added by hand.
        system.status = .on
        await model.read()
        #expect(model.status == .on && !model.hasFailed)
        await model.setOn(false)
        #expect(model.status == .on && model.hasFailed)
    }

    @Test func acceptedAndForgottenIsAFailure() async throws {
        let system = System()
        system.result = .off
        let model = try model(system)
        await model.setOn(true)
        #expect(model.hasFailed)
    }
}
