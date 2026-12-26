import FaxinaCore
import Foundation
import Observation

/// The battery now, and how it and the free space have changed.
@MainActor @Observable
public final class BatteryModel {
    private(set) var charge: BatteryCharge?
    private(set) var health: BatteryHealth?
    private(set) var hasReadCharge = false
    private(set) var hasReadHealth = false
    /// Oldest first.
    private(set) var days: [MonitorDay] = []
    public var errorMessage: String?

    private let environment: AppEnvironment
    /// The last day known to be in the history: the file is not read again every time.
    private var noted: Date?
    private var isNoting = false

    init(environment: AppEnvironment) {
        self.environment = environment
    }

    /// Keeps the charge current until the task that called it is cancelled.
    func watch() async {
        await readCharge()
        await readHealth()
        await noteToday()
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            await readCharge()
        }
    }

    func readCharge() async {
        let read = environment.monitor.charge
        charge = await Task.detached { read() }.value
        hasReadCharge = true
    }

    private func readHealth() async {
        let read = environment.monitor.health
        health = await Task.detached { read() }.value
        hasReadHealth = true
    }

    func readDays() async {
        let history = environment.monitorHistory
        do {
            days = try await Task.detached { try history.days() }.value
        } catch {
            errorMessage = message(for: error)
        }
    }

    /// Writes one line on the first time of each day. Cheap to call at any time.
    func noteToday() async {
        let now = Date()
        if let noted, Calendar.current.isDate(noted, inSameDayAs: now) { return }
        guard !isNoting else { return }
        isNoting = true
        defer { isNoting = false }
        let environment = environment
        do {
            try await Task.detached {
                guard try !environment.monitorHistory.hasNoted(now) else { return }
                // A Mac without a battery still has a disk.
                let health = environment.monitor.charge() == nil ? nil : environment.monitor.health()
                let space = environment.space()
                guard health != nil || space != nil else { return }
                try environment.monitorHistory.note(
                    MonitorDay(
                        date: now, capacity: health?.capacity, cycles: health?.cycles, free: space?.free,
                        total: space?.total))
            }.value
            noted = now
        } catch {
            // Said once a day: insisting every minute would not help.
            noted = now
            errorMessage = message(for: error)
        }
        await readDays()
    }

    /// The free space of the oldest day in the last 30, and when that was.
    var earlierSpace: (date: Date, free: Int64)? {
        let limit = Date().addingTimeInterval(-30 * 86_400)
        return days.first { $0.date >= limit && $0.free != nil && !Calendar.current.isDateInToday($0.date) }
            .flatMap { day in day.free.map { (day.date, $0) } }
    }
}
