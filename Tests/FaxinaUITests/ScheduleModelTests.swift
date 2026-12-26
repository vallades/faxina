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

        let identity = Box("uma cópia")
        let folders: Box<[String]>

        /// With a whole scan already made, unless told otherwise.
        @MainActor init(isCovered: Bool = true, isOn: Bool = true) async throws {
            box = try Sandbox()
            // The folder for files has to be there.
            try box.file("home/Docs/note.txt")
            folders = Box([box.url("work").path])
            var first = SchedulePreference.Saved()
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
            environment.identity = { [identity] in identity.value }
            let config = environment.scanConfig
            environment.scanConfig = { [folders] in
                var config = try config()
                config.roots = folders.value
                return config
            }
            self.environment = environment
            state = AppState(environment: environment)
            state.showingOnboarding = false
            state.schedule.now = { [clock] in clock.value }
            if isCovered {
                await state.smart.scan()
                #expect(state.schedule.canRun)
                state.smart.reset()
                for reset in [state.cleanup.reset, state.junk.reset, state.files.reset, state.duplicates.reset] { reset() }
                state.trash.reset()
            }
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
        let mac = try await Setup(isCovered: false, isOn: false)
        mac.model.setOn(true)
        #expect(!mac.model.schedule.isOn)
        let scan = Task { await mac.state.smart.scan() }
        while !mac.state.smart.isScanning { await Task.yield() }
        mac.state.smart.cancel()
        await scan.value
        #expect(!mac.model.canRun)
        // One step that fails is not a whole scan.
        mac.folders.value = [mac.box.url("sumiu").path]
        await mac.state.smart.scan()
        #expect(!mac.model.canRun)
        mac.folders.value = [mac.box.url("work").path]
        await mac.state.smart.scan()
        #expect(mac.model.canRun && mac.saved.value.covered != nil && mac.model.unseen == nil)
        mac.model.setOn(true)
        #expect(mac.saved.value.schedule.isOn && mac.saved.value.schedule.since == mac.clock.value)
        // The time that already passed today is not owed.
        #expect(!(await mac.round(after: 60)))
        #expect(await mac.round(after: Self.day))
    }

    /// macOS may ask again, with nobody there to answer.
    @Test func otherFoldersOrAnotherCopyWaitForThePerson() async throws {
        let mac = try await Setup()
        #expect(!mac.model.needsScan)
        #expect(!(mac.saved.value.covered ?? "").contains("work"))
        mac.identity.value = "outra cópia"
        #expect(!(await mac.round(after: Self.day)))
        #expect(mac.model.needsScan && mac.state.waitingCount == mac.state.alerts.visible.count + 1)
        mac.model.hideNeed()
        #expect(!mac.model.needsScan)
        await mac.state.smart.scan()
        #expect(mac.model.canRun)
        #expect(await mac.round(after: 60))
        mac.folders.value.append(mac.box.url("home").path)
        #expect(!(await mac.round(after: Self.day)))
        #expect(mac.model.needsScan)
    }

    @Test func otherDisksAreLeftAlone() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let asked = Box(0)
        var environment = box.environment
        environment.volumes = {
            asked.value += 1
            return []
        }
        let state = AppState(environment: environment)
        await state.smart.scan(isScheduled: true)
        #expect(asked.value == 0)
        await state.smart.scan()
        #expect(asked.value == 1)
    }

    @Test func runsOnceAndRemembersIt() async throws {
        let mac = try await Setup()
        #expect(!(await mac.round(after: 60)))
        // Asleep for days.
        #expect(await mac.round(after: 5 * Self.day))
        #expect(mac.model.unseen == mac.clock.value)
        #expect(mac.saved.value.schedule.since == mac.clock.value && !mac.saved.value.hasBegun)
        #expect(!(await mac.round(after: 60)))
        #expect(!(await reopened(mac)))
    }

    /// Opens the app again, and says whether its first round began a scan.
    private func reopened(_ mac: Setup) async -> Bool {
        let again = AppState(environment: mac.environment)
        again.schedule.now = { [clock = mac.clock] in clock.value }
        await again.schedule.check()
        guard let running = again.schedule.running else { return false }
        again.smart.cancel()
        await running.value
        return true
    }

    @Test func oneCutByTheEndOfTheAppIsTriedOnceMore() async throws {
        for before in [false, true] {
            let mac = try await Setup()
            mac.clock.value += Self.day
            mac.saved.value.hasBegun = before
            let state = AppState(environment: mac.environment)
            state.schedule.now = { [clock = mac.clock] in clock.value }
            await state.schedule.check()
            #expect(state.schedule.running != nil && mac.saved.value.hasBegun)
            // What is saved now is all that is left if the app ends here.
            let left = mac.saved.value
            #expect((left.schedule.since == mac.clock.value) == before)
            state.smart.cancel()
            await state.schedule.running?.value
            mac.saved.value = left
            #expect(await reopened(mac) == !before)
        }
    }

    @Test func waitsForThePlugForARemovalAndForWhoIsUsingIt() async throws {
        let mac = try await Setup()
        mac.isPluggedIn.value = false
        #expect(!(await mac.round(after: Self.day)))
        mac.isPluggedIn.value = true
        mac.isInUse.value = true
        #expect(!(await mac.round(after: 60)))
        mac.isInUse.value = false
        mac.model.isBlocked = { true }
        #expect(!(await mac.round(after: 60)))
        mac.model.isBlocked = { false }
        // Whatever was left open: nobody is there.
        mac.state.showingOnboarding = true
        #expect(await mac.round(after: 60))

        let other = try await Setup()
        other.isPluggedIn.value = false
        #expect(!(await other.round(after: Self.day)))
        // It does not count as another time to wait for.
        other.model.change { $0.onlyPluggedIn = false }
        #expect(await other.round(after: 60))
    }

    @Test func turningItOffStopsIt() async throws {
        let mac = try await Setup()
        mac.clock.value += Self.day
        await mac.model.check()
        let running = try #require(mac.model.running)
        while !mac.state.smart.isScanning { await Task.yield() }
        mac.model.setOn(false)
        await running.value
        #expect(mac.state.smart.phase == .idle && mac.model.unseen == nil && !mac.model.schedule.isOn)
    }

    @Test func knowsWhoJustLeft() {
        let now = Date()
        #expect(Presence.isInUse(isActive: true, idle: 10, leftAt: nil, now: now))
        #expect(!Presence.isInUse(isActive: true, idle: 600, leftAt: nil, now: now))
        #expect(Presence.isInUse(isActive: false, idle: 0, leftAt: now - 60, now: now))
        #expect(!Presence.isInUse(isActive: false, idle: 0, leftAt: now - 600, now: now))
        // Opened with the Mac, and never in front.
        #expect(!Presence.isInUse(isActive: false, idle: 0, leftAt: nil, now: now))
    }

    @Test func aClockThatWasAheadDoesNotHoldIt() async throws {
        let mac = try await Setup()
        mac.saved.value.schedule.since = mac.clock.value + 400 * Self.day
        let state = AppState(environment: mac.environment)
        state.schedule.now = { [clock = mac.clock] in clock.value }
        await state.schedule.check()
        #expect(state.schedule.running == nil && mac.saved.value.schedule.since == mac.clock.value)
        mac.clock.value += Self.day
        await state.schedule.check()
        #expect(state.schedule.running != nil)
        await state.schedule.running?.value
    }

    @Test func leavesDuplicatesOutAndSaysSo() async throws {
        let mac = try await Setup()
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
        let mac = try await Setup()
        try mac.box.project("app")
        #expect(await mac.round(after: Self.day))
        #expect(mac.state.waitingCount == mac.state.alerts.visible.count + 1)
        // On screen, with nobody in front of it.
        mac.model.markSeenIfInUse()
        #expect(mac.model.unseen != nil)
        mac.isInUse.value = true
        mac.model.markSeenIfInUse()
        #expect(mac.model.unseen == nil && mac.state.waitingCount == mac.state.alerts.visible.count)
        guard case .results = mac.state.smart.phase else { return #expect(Bool(false)) }
    }

    /// Someone came back in the middle, and is reading a list that was there.
    @Test func whatIsBeingReadStays() async throws {
        let mac = try await Setup()
        try mac.box.project("app")
        await mac.state.cleanup.scan()
        let plan = mac.state.cleanup.plan?.createdAt
        mac.isInUse.value = true
        await mac.state.smart.scan(isScheduled: true)
        #expect(plan != nil && mac.state.cleanup.plan?.createdAt == plan)
        #expect(mac.state.smart.isFromBefore(.projects))
        mac.isInUse.value = false
        await mac.state.smart.scan(isScheduled: true)
        #expect(mac.state.cleanup.plan?.createdAt != plan)
    }

    /// What was refused is only said there.
    @Test func theReportOfAnUnfinishedRemovalStays() async throws {
        let mac = try await Setup()
        try mac.box.file("home/Library/Caches/Firefox/Profiles/a/cache2/data", String(repeating: "x", count: 1_500_000))
        let isOpen = Box(false)
        var environment = mac.environment
        environment.isRunning = { _ in isOpen.value }
        let state = AppState(environment: environment)
        state.schedule.now = { [clock = mac.clock] in clock.value }
        await state.junk.scan()
        await state.reviewJunk()
        // The browser opens between the question and the answer.
        isOpen.value = true
        await state.junk.confirm()
        #expect(state.smart.status(of: .junk) == .cleaned(whole: false))
        mac.clock.value += Self.day
        await state.schedule.check()
        try await #require(state.schedule.running).value
        #expect(state.smart.status(of: .junk) == .cleaned(whole: false))
        // Asked for, it looks again.
        await state.smart.scan()
        #expect(state.smart.status(of: .junk) != .cleaned(whole: false))
    }

    @Test func onlyReads() async throws {
        let mac = try await Setup()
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
        let mac = try await Setup()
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

    @Test func tellsOnceWhenThereIsSomethingAndNobodySaw() async throws {
        let mac = try await Setup()
        let sent = Box<[String]>([]), withdrawn = Box<[String]>([])
        var environment = mac.environment
        environment.notifier = Notifier(
            status: { .allowed }, ask: { true }, send: { sent.value.append($0.id) }, withdraw: { withdrawn.value += $0 })
        environment.noticePreference = NoticePreference(
            load: {
                var settings = NoticeSettings()
                settings.isOn = true
                settings.quiet.isOn = false
                return settings
            }, save: { _ in })
        let state = AppState(environment: environment)
        state.schedule.now = { [clock = mac.clock] in clock.value }
        func day() async {
            mac.clock.value += Self.day
            await state.schedule.check()
            await state.schedule.running?.value
            await state.notices.tell()
            await state.notices.tell()
        }
        await day()
        #expect(state.schedule.unseen != nil && state.finishedScan == nil && sent.value.isEmpty)
        try mac.box.project("app")
        await day()
        #expect(state.finishedScan != nil && sent.value == [NoticesModel.scan])
        // Cleaned on its own screen: there is nothing left to say.
        withdrawn.value = []
        await state.cleanup.review()
        await state.cleanup.confirm()
        await state.notices.tell()
        #expect(state.finishedScan == nil && withdrawn.value.contains(NoticesModel.scan))
        try mac.box.project("outro")
        await day()
        #expect(sent.value == [NoticesModel.scan, NoticesModel.scan])
        withdrawn.value = []
        state.schedule.markSeen()
        #expect(withdrawn.value.contains(NoticesModel.scan))
        #expect(NoticesModel.screen(for: NoticesModel.scan) == .smartScan)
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
        // The screen keeps reading.
        await model.read()
        #expect(model.status == .on && model.hasFailed)
        system.status = .off
        await model.read()
        #expect(!model.hasFailed)
    }

    @Test func acceptedAndForgottenIsAFailure() async throws {
        let system = System()
        system.result = .off
        let model = try model(system)
        await model.setOn(true)
        #expect(model.hasFailed)
    }
}
