import Foundation
import Testing

@testable import FaxinaCore
@testable import FaxinaUI

@MainActor @Suite struct AlertsModelTests {
    private final class Mac: @unchecked Sendable {
        private let lock = NSLock()
        private var _pressure = MemoryUse.Pressure.normal
        private var _saved: [AlertLimits] = []
        private var _free: Int64 = 90_000_000
        var pressure: MemoryUse.Pressure {
            get { lock.withLock { _pressure } }
            set { lock.withLock { _pressure = newValue } }
        }
        var free: Int64 {
            get { lock.withLock { _free } }
            set { lock.withLock { _free = newValue } }
        }
        var saved: [AlertLimits] { lock.withLock { _saved } }
        func save(_ limits: AlertLimits) { lock.withLock { _saved.append(limits) } }
    }

    private func environment(_ box: Sandbox, _ mac: Mac, trashSize: Int64 = 1_000) -> AppEnvironment {
        var environment = box.environment
        environment.monitor.memory = {
            MemoryUse(total: 8, apps: 4, wired: 1, compressed: 1, pressure: mac.pressure)
        }
        environment.space = { DiskSpace(total: 100_000_000, free: mac.free) }
        environment.alertPreference = AlertPreference(
            load: {
                var limits = AlertLimits()
                limits.trashSize = trashSize
                return limits
            }, save: { mac.save($0) })
        return environment
    }

    @Test func aRoundRaisesAndEndsTheAlertOfTheDisk() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let mac = Mac()
        let state = AppState(environment: environment(box, mac))
        await state.goAround()
        #expect(state.alerts.visible.isEmpty)
        #expect(!box.exists("home/.faxina/alerts.json"))
        mac.free = 5_000_000
        await state.disk.readSpace()
        await state.goAround()
        #expect(state.alerts.visible == [.disk])
        #expect(box.exists("home/.faxina/alerts.json"))
        mac.free = 90_000_000
        await state.disk.readSpace()
        await state.goAround()
        #expect(state.alerts.visible.isEmpty)
    }

    @Test func aDismissedAlertStaysDismissedAfterReopening() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let mac = Mac()
        mac.free = 5_000_000
        let first = AppState(environment: environment(box, mac))
        await first.goAround()
        first.alerts.dismiss(.disk)
        #expect(first.alerts.visible.isEmpty)

        let second = AppState(environment: environment(box, mac))
        await second.goAround()
        #expect(second.alerts.visible.isEmpty)
        mac.free = 2_000_000
        await second.disk.readSpace()
        await second.goAround()
        #expect(second.alerts.visible == [.disk])
    }

    @Test func memoryUnderPressureTakesFiveMinutes() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let mac = Mac()
        mac.pressure = .high
        let model = AlertsModel(environment: environment(box, mac))
        var now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        model.now = { now }
        for minute in 0...5 {
            #expect(model.visible.isEmpty, "at \(minute)")
            await model.check(space: nil, capacity: nil)
            now += 60
        }
        #expect(model.visible == [.memory])
    }

    @Test func aFileItCannotReadIsLeftAloneAndToldOnce() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.file("home/.faxina/alerts.json", "outra coisa")
        let mac = Mac()
        mac.free = 5_000_000
        let state = AppState(environment: environment(box, mac))
        #expect(state.alerts.errorMessage?.contains("alerts.json") == true)
        state.alerts.errorMessage = nil
        await state.goAround()
        // It still works, only without remembering.
        #expect(state.alerts.visible == [.disk])
        state.alerts.dismiss(.disk)
        await state.goAround()
        #expect(state.alerts.visible.isEmpty && state.alerts.errorMessage == nil)
        #expect(try String(contentsOf: box.url("home/.faxina/alerts.json"), encoding: .utf8) == "outra coisa")
    }

    @Test func theTrashIsMeasuredOnceADayAndSoonerWithAnAlert() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.file("home/.Trash/pequeno", "x")
        let model = AlertsModel(environment: environment(box, Mac(), trashSize: 20_000))
        var now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        model.now = { now }
        func round() async {
            await model.check(space: nil, capacity: nil)
            await model.measuring?.value
        }
        await round()
        let first = try #require(model.readings.trash)
        try box.file("home/.Trash/grande", String(repeating: "x", count: 50_000))
        now += 3600
        await round()
        #expect(model.readings.trash == first)
        now += 86_400
        await round()
        #expect(model.visible == [.trash])

        try FileManager.default.removeItem(at: box.url("home/.Trash/grande"))
        try FileManager.default.removeItem(at: box.url("home/.Trash/pequeno"))
        now += 60
        await round()
        #expect(model.visible == [.trash])
        // Whoever opens the screen does not wait for the hour to pass.
        model.refreshTrash()
        await model.measuring?.value
        #expect(model.visible.isEmpty)
    }

    @Test func theScreenOfTheTrashAlsoTellsTheAlerts() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.file("home/.Trash/grande", String(repeating: "x", count: 50_000))
        let state = AppState(environment: environment(box, Mac()))
        await state.trash.scan()
        #expect(state.alerts.visible == [.trash])
        try FileManager.default.removeItem(at: box.url("home/.Trash/grande"))
        await state.trash.scan()
        #expect(state.alerts.visible.isEmpty)
    }

    @Test func aTrashThatCannotBeReadSaysWhy() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.file("home/.Trash/grande", String(repeating: "x", count: 50_000))
        chmod(box.url("home/.Trash").path, 0)
        defer { chmod(box.url("home/.Trash").path, 0o700) }
        let model = AlertsModel(environment: environment(box, Mac()))
        await model.check(space: nil, capacity: nil)
        await model.measuring?.value
        #expect(model.visible.isEmpty && model.trashProblem == .denied)
        #expect(AlertText.footnote(model).contains("Acesso Total ao Disco"))
        model.limits.trash = false
        #expect(!AlertText.footnote(model).contains("Acesso Total ao Disco"))
    }

    private func summary(_ content: TrashSummary.Content) -> [TrashSummary] {
        [TrashSummary(path: "/exemplo", volume: nil, content: content)]
    }

    @Test func aWriteThatFailsIsTriedAgainAndToldOnce() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.file("home/.faxina/x")
        let mac = Mac()
        mac.free = 5_000_000
        let model = AlertsModel(environment: environment(box, mac))
        let folder = box.url("home/.faxina").path
        chmod(folder, 0o500)
        defer { chmod(folder, 0o700) }
        let space = DiskSpace(total: 100_000_000, free: 5_000_000)
        await model.check(space: space, capacity: nil)
        #expect(model.visible == [.disk] && model.errorMessage != nil)
        model.errorMessage = nil
        model.dismiss(.disk)
        await model.check(space: space, capacity: nil)
        #expect(model.errorMessage == nil && !box.exists("home/.faxina/alerts.json"))
        chmod(folder, 0o700)
        await model.check(space: space, capacity: nil)
        let written = try AlertStore(fileURL: box.url("home/.faxina/alerts.json")).load()
        #expect(written.alerts[.disk]?.dismissed != nil)
        await model.measuring?.value
    }

    @Test func anOlderMeasurementNeverReplacesANewerOne() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.file("home/.Trash/pequeno")
        let model = AlertsModel(environment: environment(box, Mac(), trashSize: 20_000))
        let start = Date()
        await model.check(space: nil, capacity: nil)
        await model.measuring?.value
        let measured = model.readings.trash
        model.note(trash: summary(.read(size: 90_000, items: 1, incomplete: false)), measuredAt: start - 60)
        #expect(model.visible.isEmpty && model.readings.trash == measured)
        model.note(trash: summary(.read(size: 90_000, items: 1, incomplete: false)), measuredAt: start + 60)
        #expect(model.visible == [.trash])
    }

    /// The screen measured while the daily measurement was still going on.
    @Test func whatTheScreenMeasuredWinsOverAnEarlierStart() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.file("home/.Trash/grande", String(repeating: "x", count: 50_000))
        let model = AlertsModel(environment: environment(box, Mac()))
        await model.check(space: nil, capacity: nil)
        let running = try #require(model.measuring)
        model.note(trash: summary(.read(size: 0, items: 0, incomplete: false)), measuredAt: Date())
        await running.value
        #expect(model.visible.isEmpty && model.readings.trash == TrashReading(size: 0))
    }

    @Test func forgettingDropsTheMeasurementGoingOn() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.file("home/.Trash/grande", String(repeating: "x", count: 50_000))
        let model = AlertsModel(environment: environment(box, Mac()))
        await model.check(space: nil, capacity: nil)
        let running = try #require(model.measuring)
        model.forgetTrash()
        await running.value
        #expect(model.readings.trash == nil && model.visible.isEmpty)
        await model.check(space: nil, capacity: nil)
        await model.measuring?.value
        #expect(model.visible == [.trash])
    }

    @Test func aTrashThatCouldNotBeReadIsTriedAgainOnTheScreenAndEachHour() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        final class Broken: @unchecked Sendable { var isBroken = true }
        let file = Broken()
        try box.file("home/.Trash/grande", String(repeating: "x", count: 50_000))
        var environment = environment(box, Mac())
        let config = environment.scanConfig
        environment.scanConfig = {
            if file.isBroken { throw ConfigError.fileNotFound("x") }
            return try config()
        }
        let model = AlertsModel(environment: environment)
        var now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        model.now = { now }
        await model.check(space: nil, capacity: nil)
        await model.measuring?.value
        #expect(model.trashProblem == .unreadable)
        model.refreshTrash()
        await model.measuring?.value
        #expect(model.trashProblem == .unreadable)
        file.isBroken = false
        now += 1800
        await model.check(space: nil, capacity: nil)
        #expect(model.measuring == nil)
        now += 1800
        await model.check(space: nil, capacity: nil)
        await model.measuring?.value
        #expect(model.trashProblem == nil && model.visible == [.trash])
        // And each hour while the alert is there.
        try FileManager.default.removeItem(at: box.url("home/.Trash/grande"))
        now += 3600
        await model.check(space: nil, capacity: nil)
        await model.measuring?.value
        #expect(model.visible.isEmpty)
    }

    @Test func protectingTheTrashEndsItsAlertButAFailedReadingDoesNot() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let model = AlertsModel(environment: environment(box, Mac()))
        let start = Date()
        model.note(trash: summary(.read(size: 90_000, items: 1, incomplete: true)), measuredAt: start)
        #expect(AlertText.detail(.trash, model.readings, days: []).contains("ou mais"))
        model.note(trash: summary(.denied), measuredAt: start)
        #expect(model.visible == [.trash])
        #expect(!AlertText.footnote(model).contains("sem alerta"))
        model.note(trash: summary(.protected), measuredAt: start)
        #expect(model.visible.isEmpty)
        #expect(AlertText.footnote(model).contains("protegida"))
    }

    @Test func anotherLimitStartsOver() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.file("home/.Trash/grande", String(repeating: "x", count: 50_000))
        let model = AlertsModel(environment: environment(box, Mac()))
        await model.check(space: DiskSpace(total: 100_000_000, free: 9_000_000), capacity: nil)
        await model.measuring?.value
        #expect(model.visible == [.disk, .trash])
        // Within the gap of the new limits, where an old alert would hold on.
        model.limits.diskFree = 8_900_000
        #expect(model.visible == [.trash])
        let size = try #require(model.readings.trash?.size)
        model.limits.trashSize = size + 100
        await model.measuring?.value
        #expect(model.visible.isEmpty)
        // Emptied in the meantime: the size from before does not count.
        try FileManager.default.removeItem(at: box.url("home/.Trash/grande"))
        model.limits.trashSize = 1_000
        #expect(model.visible.isEmpty)
        await model.measuring?.value
        #expect(model.visible.isEmpty)
    }

    @Test func nothingIsMeasuredDuringARemoval() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let model = AlertsModel(environment: environment(box, Mac()))
        model.isBlocked = { true }
        await model.check(space: nil, capacity: nil)
        #expect(model.measuring == nil)
        model.isBlocked = { false }
        await model.check(space: nil, capacity: nil)
        #expect(model.measuring != nil)
        await model.measuring?.value
    }

    @Test func theChoicesAreSavedAndTakeEffectAtOnce() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let mac = Mac()
        mac.free = 5_000_000
        let state = AppState(environment: environment(box, mac))
        await state.goAround()
        #expect(state.alerts.visible == [.disk])
        state.alerts.limits.disk = false
        #expect(state.alerts.visible.isEmpty)
        #expect(mac.saved.map(\.disk) == [false])
        state.alerts.limits.disk = false
        #expect(mac.saved.count == 1)
    }

    /// Reading for alerts must leave the disk as it was.
    @Test func aRoundChangesNothingButItsOwnFiles() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.file("home/.Trash/pasta/arquivo", String(repeating: "x", count: 50_000))
        try box.file("home/Docs/nota.txt")
        try box.looseProject("app")
        func files() -> [String] {
            (FileManager.default.enumerator(atPath: box.root.path)?.allObjects as? [String] ?? [])
                .filter { !$0.hasPrefix("home/.faxina") }.sorted()
        }
        let before = files()
        let state = AppState(environment: environment(box, Mac()))
        await state.goAround()
        await state.alerts.measuring?.value
        state.alerts.dismiss(.trash)
        await state.goAround()
        #expect(files() == before)
    }

    @Test func eachAlertLeadsToTheScreenThatDealsWithIt() {
        #expect(AlertKind.allCases.map(\.screen) == [.smartScan, .live, .battery, .trash])
    }

    @Test func theTextsUseWhatIsKnown() {
        let day = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let days = [
            MonitorDay(date: day, capacity: 84, cycles: nil, free: nil, total: nil),
            MonitorDay(date: day + 86_400, capacity: 76, cycles: nil, free: nil, total: nil),
        ]
        #expect(AlertText.detail(.battery, AlertReadings(capacity: 76), days: days)
            == "Segura 76% do que segurava quando era nova. Em \(DisplayText.day(day)) eram 84%.")
        #expect(!AlertText.detail(.battery, AlertReadings(capacity: 90), days: days).contains("eram"))
        #expect(AlertText.detail(.trash, AlertReadings(), days: []) == "Esvaziar é com você, no Finder.")
        #expect(AlertText.since(day, now: day + 60).hasPrefix("Desde hoje às "))
        #expect(AlertText.since(day, now: day + 86_400 * 2) == "Desde \(DisplayText.dateTime(day))")
    }
}
