import FaxinaCore
import Foundation
import Observation

/// What goes through the network now, in all and by app. Keeps nothing on disk.
@MainActor @Observable
public final class NetworkModel {
    enum Direction: String, CaseIterable, Identifiable {
        case received = "Recebendo"
        case sent = "Enviando"
        var id: Self { self }
    }

    struct Amount: Equatable {
        var received = 0.0
        var sent = 0.0

        subscript(direction: Direction) -> Double { direction == .received ? received : sent }

        static func + (one: Amount, other: Amount) -> Amount {
            Amount(received: one.received + other.received, sent: one.sent + other.sent)
        }
    }

    struct AppFlow: Identifiable, Equatable {
        var id: String
        var name: String
        var appPath: String?
        /// Bytes in a second. `nil` while it is not known.
        var rate: Amount?
        /// Bytes since the screen began to look.
        var total = Amount()
    }

    /// Since the Mac started.
    private(set) var total: NetworkTotal.Count?
    /// Bytes in a second.
    private(set) var rate: Amount?
    /// The last ones, oldest first.
    private(set) var history: [Amount] = []
    private(set) var apps: [AppFlow] = []
    private(set) var hasReadTotal = false
    private(set) var hasReadApps = false
    /// The last question about the apps had no answer.
    private(set) var isMissingApps = false
    var direction = Direction.received

    var interval = Duration.seconds(2)
    /// How long each question about the apps lasts.
    var seconds = 5
    static let historyLimit = 60

    private let source: MonitorSource
    private let totalLoop = SharedLoop()
    private let appsLoop = SharedLoop()
    private var earlier: (total: NetworkTotal, at: ContinuousClock.Instant)?
    /// Goes on for some seconds after everyone left: whoever comes back waits for the same one.
    private var question: Task<[NetworkFlow]?, Never>?

    init(environment: AppEnvironment) {
        source = environment.monitor
    }

    /// Keeps the numbers current until the task that called it is cancelled.
    func watch() async {
        totalLoop.enter { [weak self] in await self?.runTotal() }
        appsLoop.enter { [weak self] in await self?.runApps() }
        await SharedLoop.untilCancelled()
        appsLoop.leave()
        totalLoop.leave()
    }

    /// Without asking about each app, which takes another program.
    func watchTotal() async {
        await totalLoop.join { [weak self] in await self?.runTotal() }
    }

    private func runTotal() async {
        // What was read before the screen went away is not from now.
        earlier = nil
        rate = nil
        history = []
        hasReadTotal = false
        while !Task.isCancelled {
            await readTotal()
            try? await Task.sleep(for: interval)
        }
    }

    private func runApps() async {
        forgetSpeeds()
        while !Task.isCancelled {
            let isAnswered = await readApps()
            // An answer takes `seconds`; a refusal comes at once and must not be repeated without rest.
            if !isAnswered { try? await Task.sleep(for: .seconds(seconds)) }
        }
    }

    func readTotal() async {
        let read = source.networkTotal
        let found = await waiting(for: read)
        guard !Task.isCancelled else { return }
        let now = ContinuousClock.now
        defer { earlier = found.map { ($0, now) } }
        total = found?.all
        guard let found, let earlier else {
            if found == nil {
                hasReadTotal = true
                rate = nil
            }
            return
        }
        hasReadTotal = true
        let elapsed = (now - earlier.at) / .seconds(1)
        guard elapsed > 0 else { return }
        guard let change = found.change(since: earlier.total) else {
            rate = nil
            return
        }
        let rate = Amount(received: Double(change.received) / elapsed, sent: Double(change.sent) / elapsed)
        self.rate = rate
        history = (history + [rate]).suffix(Self.historyLimit)
    }

    @discardableResult
    func readApps() async -> Bool {
        let flows = await askAboutApps()
        guard !Task.isCancelled else { return false }
        hasReadApps = true
        isMissingApps = flows == nil
        guard let flows else {
            forgetSpeeds()
            return false
        }
        let open = source.openApps()
        let openApps = Dictionary(open.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        let paths = openApps.mapValues(\.path)
        var found = Dictionary(uniqueKeysWithValues: apps.map { ($0.id, $0) })
        for id in found.keys { found[id]?.rate = Amount() }
        for flow in flows where flow.received > 0 || flow.sent > 0 {
            let owner = ProcessSampler.owner(of: flow.pid, path: source.path(flow.pid) ?? flow.name, openApps: paths)
            let amount = Amount(received: Double(flow.received), sent: Double(flow.sent))
            let isKnown = found[owner.id] != nil
            var app = found[owner.id] ?? AppFlow(id: owner.id, name: owner.name, appPath: owner.appPath)
            if !isKnown, let name = open.first(where: { $0.path == owner.id })?.name { app.name = name }
            app.rate = (app.rate ?? Amount()) + Amount(received: amount.received / Double(seconds), sent: amount.sent / Double(seconds))
            app.total = app.total + amount
            found[owner.id] = app
        }
        apps = Array(found.values)
        return true
    }

    private func askAboutApps() async -> [NetworkFlow]? {
        if let question { return await question.value }
        let (ask, seconds) = (source.networkFlows, seconds)
        let question = Task {
            let flows = await waiting { ask(seconds) }
            self.question = nil
            return flows
        }
        self.question = question
        return await question.value
    }

    /// An old speed is not the one of now.
    private func forgetSpeeds() {
        for index in apps.indices { apps[index].rate = nil }
    }

    /// Those with the most now, then those with the most so far.
    func top(_ count: Int, by direction: Direction) -> [AppFlow] {
        let sorted = apps.sorted { one, other in
            let (rate, otherRate) = (one.rate?[direction] ?? 0, other.rate?[direction] ?? 0)
            if rate != otherRate { return rate > otherRate }
            if one.total[direction] != other.total[direction] { return one.total[direction] > other.total[direction] }
            return one.id < other.id
        }
        return Array(sorted.prefix(count))
    }
}
