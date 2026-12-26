import AppKit
import FaxinaCore
import Foundation
import Observation

/// What the person chose about the scheduled scan. Only the app uses it.
public struct SchedulePreference: Sendable {
    public struct Saved: Codable, Sendable, Equatable {
        public var schedule = ScanSchedule()
        /// Someone was there for a whole scan, to answer what macOS asks about the folders.
        public var hasScanned = false

        public init() {}
    }

    public var load: @Sendable () -> Saved
    public var save: @Sendable (Saved) -> Void

    public init(load: @escaping @Sendable () -> Saved, save: @escaping @Sendable (Saved) -> Void) {
        self.load = load
        self.save = save
    }

    private static let key = "schedule"
    public static let live = SchedulePreference(
        load: {
            UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
        },
        save: { UserDefaults.standard.set(try? JSONEncoder().encode($0), forKey: key) })
}

/// Runs the smart scan at the chosen time. It only looks: what was found waits on its
/// screens for the person to decide.
@MainActor @Observable
public final class ScheduleModel {
    private(set) var hasScanned: Bool
    var schedule: ScanSchedule {
        didSet {
            guard schedule != oldValue else { return }
            save()
        }
    }
    /// A scheduled scan that finished and that nobody saw yet.
    private(set) var unseen: Date?
    private(set) var running: Task<Void, Never>?

    @ObservationIgnored var now: () -> Date = { Date() }
    /// Something is being removed, or the first run screen is open.
    @ObservationIgnored var isBlocked: () -> Bool = { false }
    @ObservationIgnored var onSeen: () -> Void = {}

    private let environment: AppEnvironment
    private let smart: SmartScanModel

    init(environment: AppEnvironment, smart: SmartScanModel) {
        self.environment = environment
        self.smart = smart
        let saved = environment.schedulePreference.load()
        schedule = saved.schedule
        hasScanned = saved.hasScanned
        smart.onFinish = { [weak self] isScheduled in self?.noteScan(isScheduled: isScheduled) }
        smart.onStart = { [weak self] in self?.markSeen() }
    }

    var canTurnOn: Bool { hasScanned }

    func setOn(_ isOn: Bool) {
        guard !isOn || canTurnOn else { return }
        change { $0.isOn = isOn }
    }

    /// From now on: a time that has passed today is for the next day.
    func change(_ edit: (inout ScanSchedule) -> Void) {
        var next = schedule
        edit(&next)
        guard next != schedule else { return }
        next.since = now()
        schedule = next
    }

    /// Once a minute. Never waits for the scan.
    func check() async {
        guard schedule.isOn, hasScanned else { return }
        let time = now()
        // Left by a clock that was ahead: it would hold the schedule until then.
        if let since = schedule.since, since > time { schedule.since = time }
        guard schedule.isDue(time), running == nil, !smart.isScanning, !isBlocked(), !environment.isInUse() else { return }
        if schedule.onlyPluggedIn {
            let read = environment.monitor.charge
            // A Mac without a battery is always plugged in.
            guard await Task.detached(operation: { read()?.isPluggedIn ?? true }).value else { return }
            guard running == nil, !smart.isScanning, !isBlocked() else { return }
        }
        // Before looking: one that fails is not tried again every minute.
        schedule.since = time
        running = Task { [weak self, smart] in
            await smart.scan(isScheduled: true)
            self?.running = nil
        }
    }

    func markSeen() {
        guard unseen != nil else { return }
        unseen = nil
        onSeen()
    }

    private func noteScan(isScheduled: Bool) {
        if isScheduled {
            unseen = now()
        } else if !hasScanned {
            hasScanned = true
            save()
        }
    }

    private func save() {
        var saved = SchedulePreference.Saved()
        saved.schedule = schedule
        saved.hasScanned = hasScanned
        environment.schedulePreference.save(saved)
    }
}
