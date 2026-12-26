import CryptoKit
import FaxinaCore
import Foundation
import Observation

/// What the person chose about the scheduled scan. Only the app uses it.
public struct SchedulePreference: Sendable {
    public struct Saved: Codable, Sendable, Equatable {
        public var schedule = ScanSchedule()
        /// What a whole scan covered, with someone there to answer what macOS asks: a
        /// summary of the folders and of this copy of Faxina, which says none of them.
        public var covered: String?
        /// One began and was not seen to end.
        public var hasBegun = false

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
    private var saved: SchedulePreference.Saved {
        didSet { if saved != oldValue { environment.schedulePreference.save(saved) } }
    }
    /// A whole scan was made of these folders, by this copy of Faxina.
    private(set) var canRun = false
    /// The person knows that it waits for a scan.
    private var hidesNeed = false
    /// A scheduled scan that finished and that nobody saw yet.
    private(set) var unseen: Date?
    private(set) var running: Task<Void, Never>?

    @ObservationIgnored var now: () -> Date = { Date() }
    /// Something is being removed.
    @ObservationIgnored var isBlocked: () -> Bool = { false }
    @ObservationIgnored var onSeen: () -> Void = {}

    private let environment: AppEnvironment
    private let smart: SmartScanModel
    /// The coverage when the scan that is running began.
    private var begun: String?

    init(environment: AppEnvironment, smart: SmartScanModel) {
        self.environment = environment
        self.smart = smart
        saved = environment.schedulePreference.load()
        readCoverage()
        smart.onStart = { [weak self] in
            guard let self else { return }
            markSeen()
            begun = coverage()
        }
        smart.onFinish = { [weak self] isScheduled, isWhole in self?.noteScan(isScheduled: isScheduled, isWhole: isWhole) }
    }

    var schedule: ScanSchedule { saved.schedule }
    /// On, and waiting for the person to make a scan.
    var needsScan: Bool { schedule.isOn && !canRun && !hidesNeed }

    func setOn(_ isOn: Bool) {
        readCoverage()
        guard !isOn || canRun else { return }
        change { $0.isOn = isOn }
        if !isOn, running != nil { smart.cancel() }
    }

    /// From now on: a time that has passed today is for the next day.
    func change(_ edit: (inout ScanSchedule) -> Void) {
        var next = schedule
        edit(&next)
        guard next != schedule else { return }
        var sameTime = next
        sameTime.onlyPluggedIn = schedule.onlyPluggedIn
        if sameTime != schedule {
            next.since = now()
            saved.hasBegun = false
        }
        saved.schedule = next
    }

    /// Once a minute. Never waits for the scan.
    func check() async {
        guard schedule.isOn else { return }
        let time = now()
        // Left by a clock that was ahead: it would hold the schedule until then.
        if let since = schedule.since, since > time { saved.schedule.since = time }
        guard schedule.isDue(time), isFree else { return }
        readCoverage()
        guard canRun else { return }
        if schedule.onlyPluggedIn {
            let read = environment.monitor.charge
            // A Mac without a battery is always plugged in.
            guard await Task.detached(operation: { read()?.isPluggedIn ?? true }).value else { return }
            guard schedule.isOn, isFree else { return }
        }
        // Interrupted by the end of the app, it is owed once more, and only once: one that
        // ends the app must not do it forever.
        if saved.hasBegun { saved.schedule.since = time }
        saved.hasBegun = true
        running = Task { [weak self, smart] in
            await smart.scan(isScheduled: true)
            self?.finish(time)
        }
    }

    private var isFree: Bool { running == nil && !smart.isScanning && !isBlocked() && !environment.isInUse() }

    /// Also when it failed or was cancelled: it is not tried again every minute.
    private func finish(_ start: Date) {
        running = nil
        saved.hasBegun = false
        if let since = schedule.since, since < start { saved.schedule.since = start }
    }

    // MARK: - Seen

    func markSeen() {
        guard unseen != nil else { return }
        unseen = nil
        onSeen()
    }

    /// The result is on screen. Without someone in front of it, that means nothing.
    func markSeenIfInUse() {
        if unseen != nil, environment.isInUse() { markSeen() }
    }

    func hideNeed() { hidesNeed = true }

    private func noteScan(isScheduled: Bool, isWhole: Bool) {
        if isScheduled {
            unseen = now()
        } else if isWhole, let begun, begun == coverage(), !isAnyFolderOut() {
            saved.covered = begun
            readCoverage()
        }
    }

    // MARK: - Coverage

    /// The folders may have changed, here or in the file.
    func readCoverage() {
        let can = saved.covered != nil && saved.covered == coverage()
        if can != canRun {
            canRun = can
            hidesNeed = false
        }
    }

    /// One that was not there: when it comes back, macOS may ask about it.
    private func isAnyFolderOut() -> Bool {
        guard let config = try? environment.scanConfig() else { return true }
        let folders = Set((config.roots + (config.fileRoots ?? [])).map { ($0 as NSString).expandingTildeInPath })
        return smart.skipped.contains { folders.contains($0.path) }
    }

    private func coverage() -> String? {
        guard let config = try? environment.scanConfig() else { return nil }
        let parts = config.roots.sorted() + ["-"] + (config.fileRoots ?? []).sorted() + ["-", environment.identity()]
        return SHA256.hash(data: Data(parts.joined(separator: "\n").utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
