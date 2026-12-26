import FaxinaCore
import Foundation
import Observation

/// Which alerts are on and when they show up. Only the app uses it, so it is not in the
/// file that the command line reads.
public struct AlertPreference: Sendable {
    public var load: @Sendable () -> AlertLimits
    public var save: @Sendable (AlertLimits) -> Void

    public init(load: @escaping @Sendable () -> AlertLimits, save: @escaping @Sendable (AlertLimits) -> Void) {
        self.load = load
        self.save = save
    }

    private static let key = "alerts"
    public static let live = AlertPreference(
        load: {
            UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(AlertLimits.self, from: $0) }
                ?? AlertLimits()
        },
        save: { UserDefaults.standard.set(try? JSONEncoder().encode($0), forKey: key) })
}

/// What needs attention now. Only reads: each alert leads to a screen, and what is done
/// about it is done there.
@MainActor @Observable
public final class AlertsModel {
    /// The last known.
    private(set) var readings = AlertReadings()
    private(set) var book = AlertBook()
    /// Why the Trash was not measured, when it was not.
    private(set) var trashProblem: TrashSummary.Content?
    public var errorMessage: String?
    public var limits: AlertLimits {
        didSet {
            guard limits != oldValue else { return }
            environment.alertPreference.save(limits)
            // With another limit it is another alert: the old one would hold on to the gap
            // between showing up and going away.
            var book = book
            if limits.diskFree != oldValue.diskFree { book.alerts[.disk] = nil }
            if limits.trashSize != oldValue.trashSize { book.alerts[.trash] = nil }
            if limits.trashSize != oldValue.trashSize || limits.trash != oldValue.trash {
                // It may have been emptied since the last time.
                readings.trash = nil
                trashMeasuredAt = nil
            }
            keep(AlertRules.next(book, readings, limits, now: now()))
            measureTrashIfDue()
        }
    }

    @ObservationIgnored var now: () -> Date = { Date() }
    /// With those still to be seen, when they change.
    @ObservationIgnored var onChange: ([AlertKind]) -> Void = { _ in }
    /// Something is being removed.
    @ObservationIgnored var isBlocked: () -> Bool = { false }

    private let environment: AppEnvironment
    /// Nothing is written over a file that could not be read.
    private var mayWrite = true
    /// The last write failed: to be tried again.
    private var isUnsaved = false
    private var hasToldFailure = false
    /// When the last measurement began.
    private var trashMeasuredAt: Date?
    private(set) var measuring: Task<Void, Never>?
    private var generation = 0

    init(environment: AppEnvironment) {
        self.environment = environment
        limits = environment.alertPreference.load()
        do {
            book = AlertRules.reopened(try environment.alertStore.load())
        } catch {
            mayWrite = false
            errorMessage = message(for: error)
        }
    }

    var visible: [AlertKind] { book.visible }

    /// Cheap enough for once a minute. The Trash is measured apart, once a day.
    func check(space: DiskSpace?, capacity: Int?) async {
        let read = environment.monitor.memory
        let memory = await Task.detached { read() }.value
        readings.space = space
        readings.pressure = memory?.pressure
        readings.capacity = capacity
        apply()
        measureTrashIfDue()
    }

    func dismiss(_ kind: AlertKind) {
        keep(AlertRules.dismiss(kind, in: book, readings, now: now()))
    }

    func untold(now: Date) -> [AlertKind] { AlertRules.untold(book, now: now) }
    func markTold(_ kinds: [AlertKind], sent: Bool = true, now: Date) {
        keep(AlertRules.markTold(kinds, in: book, sent: sent, now: now))
    }

    // MARK: - Trash

    /// Someone is looking: it may have been emptied since, or may be readable by now.
    func refreshTrash() {
        guard limits.trash, book.alerts[.trash] != nil || trashProblem != nil else { return }
        measureTrash()
    }

    /// Measured by the screen of the Trash, which also waits for the other disks: by now
    /// there may be a newer measurement.
    func note(trash found: [TrashSummary], measuredAt start: Date) {
        if let last = trashMeasuredAt, start < last { return }
        generation += 1
        measuring?.cancel()
        measuring = nil
        trashMeasuredAt = start
        take(found.first { $0.volume == nil })
    }

    /// The protected folders changed, and with them what may be read.
    func forgetTrash() {
        generation += 1
        measuring?.cancel()
        measuring = nil
        trashMeasuredAt = nil
        trashProblem = nil
        readings.trash = nil
    }

    private func measureTrashIfDue() {
        guard limits.trash else { return }
        if let last = trashMeasuredAt {
            // Sooner while there is an alert, which should go away soon after the Trash is emptied.
            // The same when it could not be read, which costs next to nothing.
            let wait: TimeInterval = book.visible.contains(.trash) || trashProblem != nil ? 3600 : 86_400
            let elapsed = now().timeIntervalSince(last)
            guard elapsed >= wait || elapsed < 0 else { return }
        }
        measureTrash()
    }

    private func measureTrash() {
        guard measuring == nil, !isBlocked() else { return }
        trashMeasuredAt = now()
        generation += 1
        let run = generation
        let environment = environment
        // Never in the way of the other alerts: a large Trash takes long.
        measuring = Task { [weak self] in
            let task = Task.detached(priority: .utility) {
                // Only the one of the home folder: asking about the others may wake a disk.
                try TrashScanner(config: environment.scanConfig(), home: environment.home, volumes: []).scan()
            }
            let found = try? await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            guard let self, run == self.generation else { return }
            measuring = nil
            take(found?.first)
        }
    }

    private func take(_ summary: TrashSummary?) {
        if case .read(let size, _, let incomplete)? = summary?.content {
            readings.trash = TrashReading(size: size, isPartial: incomplete)
            trashProblem = nil
        } else {
            readings.trash = nil
            trashProblem = summary?.content ?? .unreadable
        }
        var book = book
        // Not a reading that failed: the person asked for it not to be looked at.
        if trashProblem == .protected { book.alerts[.trash] = nil }
        keep(AlertRules.next(book, readings, limits, now: now()))
    }

    // MARK: - Book

    /// For tests.
    func replace(_ book: AlertBook) { self.book = book }

    private func apply() { keep(AlertRules.next(book, readings, limits, now: now())) }

    private func keep(_ next: AlertBook) {
        if next.alerts != book.alerts || next.told != book.told { isUnsaved = true }
        let hasChanged = next.visible != book.visible
        book = next
        if hasChanged { onChange(next.visible) }
        guard isUnsaved, mayWrite else { return }
        do {
            try environment.alertStore.save(next)
            isUnsaved = false
        } catch {
            // Tried again on the next round, since a full disk may have room by then. Said once.
            if !hasToldFailure { errorMessage = message(for: error) }
            hasToldFailure = true
        }
    }
}
