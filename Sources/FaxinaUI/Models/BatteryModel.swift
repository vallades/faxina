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
    /// Asked for the record of the day, without an answer.
    private var refusals = 0
    private var healthQuestion: Task<BatteryHealth?, Never>?
    private var healthReadAt: ContinuousClock.Instant?

    init(environment: AppEnvironment) {
        self.environment = environment
    }

    /// Keeps the charge current until the task that called it is cancelled.
    func watch() async {
        await readCharge()
        guard !Task.isCancelled else { return }
        await readHealth()
        guard !Task.isCancelled else { return }
        await noteToday()
        await watchCharge()
    }

    /// Only the charge, which costs nothing to know.
    func watchCharge() async {
        while !Task.isCancelled {
            await readCharge()
            try? await Task.sleep(for: .seconds(10))
        }
    }

    func readCharge() async {
        let read = environment.monitor.charge
        charge = await waiting(for: read)
        hasReadCharge = true
    }

    /// It changes over months and takes another program to know: one question at a time, and
    /// none for a while after an answer. Without an answer, the last one is still good.
    @discardableResult
    private func readHealth() async -> BatteryHealth? {
        if let healthReadAt, ContinuousClock.now - healthReadAt < .seconds(600) { return health }
        if let healthQuestion { return await healthQuestion.value }
        let read = environment.monitor.health
        let question = Task { await waiting(for: read) }
        healthQuestion = question
        let found = await question.value
        healthQuestion = nil
        hasReadHealth = true
        if let found {
            health = found
            healthReadAt = .now
        }
        return found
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
            guard try await Task.detached(operation: { try !environment.monitorHistory.hasNoted(now) }).value else {
                noted = now
                return await readDays()
            }
            // A Mac without a battery still has a disk.
            let hasBattery = await Task.detached { environment.monitor.charge() != nil }.value
            let health = hasBattery ? await readHealth() : nil
            if hasBattery, health == nil {
                // The line of a day is written once. Better to ask again later than to lose the battery.
                refusals += 1
                guard refusals >= 3 else { return await readDays() }
            }
            refusals = 0
            try await Task.detached {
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
