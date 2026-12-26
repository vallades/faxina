import Foundation
import Testing

@testable import FaxinaCore
@testable import FaxinaUI

extension Notifier {
    /// No test asks macOS for anything, much less shows a notification.
    static let none = Notifier(status: { .notAsked }, ask: { false }, send: { _ in }, withdraw: { _ in })
}

@MainActor @Suite struct NoticesModelTests {
    /// A made up center of notifications.
    private final class Center: @unchecked Sendable {
        struct Refused: Error {}
        private let lock = NSLock()
        private var _status = Notifier.Status.notAsked
        private var _sent: [Notice] = []
        private var _withdrawn: [String] = []
        private var _asked = 0
        private var _fails = false
        var answer = Notifier.Status.allowed
        var status: Notifier.Status {
            get { lock.withLock { _status } }
            set { lock.withLock { _status = newValue } }
        }
        var fails: Bool {
            get { lock.withLock { _fails } }
            set { lock.withLock { _fails = newValue } }
        }
        var sent: [String] { lock.withLock { _sent.map(\.id) } }
        var withdrawn: [String] { lock.withLock { _withdrawn } }
        var asked: Int { lock.withLock { _asked } }
        var notifier: Notifier {
            Notifier(
                status: { self.status },
                ask: {
                    self.lock.withLock { self._asked += 1 }
                    if self.fails { throw Refused() }
                    self.status = self.answer
                    return self.answer == .allowed
                },
                send: { notice in
                    if self.fails { throw Refused() }
                    self.lock.withLock { self._sent.append(notice) }
                },
                withdraw: { ids in self.lock.withLock { self._withdrawn += ids } })
        }
    }

    private final class Setup {
        let box: Sandbox
        let center = Center()
        let alerts: AlertsModel
        let model: NoticesModel
        /// Noon, far from the quiet hours.
        var now = Calendar.current.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 12))!

        @MainActor init(isOn: Bool = false) throws {
            box = try Sandbox()
            var environment = box.environment
            environment.notifier = center.notifier
            var settings = NoticeSettings()
            settings.isOn = isOn
            environment.noticePreference = NoticePreference(load: { [settings] in settings }, save: { _ in })
            environment.alertPreference = AlertPreference(
                load: {
                    var limits = AlertLimits()
                    limits.trash = false
                    return limits
                }, save: { _ in })
            alerts = AlertsModel(environment: environment)
            model = NoticesModel(environment: environment, alerts: alerts)
            if isOn { center.status = .allowed }
            alerts.now = { [unowned self] in now }
            model.now = { [unowned self] in now }
        }
        deinit { box.remove() }

        @MainActor func round(free: Int64, after seconds: TimeInterval = 60) async {
            now += seconds
            await alerts.check(space: DiskSpace(total: 100, free: free), capacity: nil)
            await model.tell()
        }
    }

    @Test func nothingIsAskedOrSentUntilThePersonTurnsItOn() async throws {
        let mac = try Setup()
        await mac.round(free: 1)
        await mac.model.readStatus()
        #expect(mac.alerts.visible == [.disk])
        #expect(mac.center.asked == 0 && mac.center.sent.isEmpty)
        await mac.model.setOn(true)
        #expect(mac.center.asked == 1 && mac.model.settings.isOn)
        // The alert was on screen already.
        await mac.round(free: 1)
        #expect(mac.center.sent.isEmpty)
    }

    @Test func aRefusalLeavesItOff() async throws {
        let mac = try Setup()
        mac.center.answer = .denied
        await mac.model.setOn(true)
        #expect(!mac.model.settings.isOn && mac.model.status == .denied && mac.model.errorMessage == nil)
        mac.center.status = .notAsked
        mac.center.fails = true
        await mac.model.setOn(true)
        #expect(!mac.model.settings.isOn && mac.model.errorMessage != nil)
    }

    @Test func oneNotificationForEachAlertAndOneADay() async throws {
        let mac = try Setup(isOn: true)
        for _ in 0..<5 { await mac.round(free: 5) }
        #expect(mac.center.sent == ["disk"])
        // It passed and came back on the same day.
        await mac.round(free: 90)
        await mac.round(free: 5)
        #expect(mac.center.sent == ["disk"] && mac.alerts.visible == [.disk])
        await mac.round(free: 5, after: 86_400)
        #expect(mac.center.sent == ["disk", "disk"])
        for _ in 0..<3 { await mac.round(free: 5, after: 86_400) }
        #expect(mac.center.sent == ["disk", "disk"])
    }

    @Test func theQuietHoursPutItOffWhileItIsStillTrue() async throws {
        let mac = try Setup(isOn: true)
        await mac.round(free: 5, after: 11 * 3600)
        await mac.round(free: 5, after: 8 * 3600)
        #expect(mac.center.sent.isEmpty)
        await mac.round(free: 5, after: 3600)
        #expect(mac.center.sent == ["disk"])

        let other = try Setup(isOn: true)
        await other.round(free: 5, after: 11 * 3600)
        await other.round(free: 90, after: 10 * 3600)
        #expect(other.center.sent.isEmpty)
    }

    @Test func severalAtOnceAreASingleNotification() async throws {
        let mac = try Setup(isOn: true)
        let now = mac.now
        mac.alerts.replace(AlertBook(alerts: [
            .disk: ActiveAlert(since: now), .memory: ActiveAlert(since: now), .battery: ActiveAlert(since: now),
        ]))
        await mac.model.tell()
        await mac.model.tell()
        #expect(mac.center.sent == [NoticesModel.together])
    }

    @Test func theBatteryAndTheTrashWaitForThePerson() async throws {
        let mac = try Setup(isOn: true)
        mac.alerts.replace(AlertBook(alerts: [
            .battery: ActiveAlert(since: mac.now), .trash: ActiveAlert(since: mac.now),
        ]))
        await mac.model.tell()
        #expect(mac.center.sent.isEmpty)
    }

    @Test func whatFailedOrWasBlockedIsNotCountedAsTold() async throws {
        let mac = try Setup(isOn: true)
        mac.center.status = .denied
        await mac.round(free: 5)
        #expect(mac.center.sent.isEmpty && mac.model.status == .denied)
        mac.center.status = .allowed
        mac.center.fails = true
        await mac.round(free: 5)
        #expect(mac.center.sent.isEmpty)
        mac.center.fails = false
        await mac.round(free: 5)
        #expect(mac.center.sent == ["disk"])
    }

    @Test func dismissingTakesTheNotificationAway() async throws {
        let mac = try Setup(isOn: true)
        await mac.round(free: 5)
        #expect(!mac.center.withdrawn.contains("disk"))
        mac.alerts.dismiss(.disk)
        #expect(mac.center.withdrawn.contains("disk") && mac.center.withdrawn.contains(NoticesModel.together))
    }

    @Test func reopeningDoesNotTellAgain() async throws {
        let mac = try Setup(isOn: true)
        await mac.round(free: 5)
        var environment = mac.box.environment
        environment.notifier = mac.center.notifier
        environment.noticePreference = NoticePreference(
            load: { var settings = NoticeSettings(); settings.isOn = true; return settings }, save: { _ in })
        let alerts = AlertsModel(environment: environment)
        let model = NoticesModel(environment: environment, alerts: alerts)
        let now = mac.now + 60
        alerts.now = { now }
        model.now = { now }
        await alerts.check(space: DiskSpace(total: 100, free: 5), capacity: nil)
        await model.tell()
        #expect(alerts.visible == [.disk] && mac.center.sent == ["disk"])
        await alerts.measuring?.value
    }

    @Test func eachNotificationOpensItsScreen() {
        #expect(AlertKind.allCases.map { NoticesModel.screen(for: NoticeText.notice([$0]).id) } == AlertKind.allCases.map(\.screen))
        #expect(NoticesModel.screen(for: NoticeText.notice([.disk, .memory]).id) == .alerts)
        #expect(NoticesModel.screen(for: NoticeText.test.id) == .settings)
        #expect(NoticesModel.screen(for: "de outra versão") == .alerts)
    }
}
