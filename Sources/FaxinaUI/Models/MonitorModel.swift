import FaxinaCore
import Foundation
import Observation

/// How the Mac is now. Reads only while some screen is looking, and keeps nothing on disk.
@MainActor @Observable
public final class MonitorModel {
    enum Order: String, CaseIterable, Identifiable {
        case memory = "Memória"
        case cpu = "CPU"
        case energy = "Energia"
        var id: Self { self }
    }

    private(set) var memory: MemoryUse?
    /// From 0 to 1, for all the cores together.
    private(set) var cpu: Double?
    /// The last ones, oldest first.
    private(set) var cpuHistory: [Double] = []
    private(set) var apps: [AppUse] = []
    /// Twice, so that whatever is still missing is what macOS does not say.
    private(set) var hasRead = false
    /// Apps asked to close that are still open.
    private(set) var closing: Set<AppUse.ID> = []
    var order = Order.memory
    public var errorMessage: String?

    /// How long an app has to close before the screen says that it is still open.
    var patience = Duration.seconds(10)
    var interval = Duration.seconds(2)
    /// The processor needs two readings: the second comes soon.
    var firstInterval = Duration.milliseconds(500)
    static let historyLimit = 60

    private let source: MonitorSource
    private var openApps: [String: [OpenApp]] = [:]
    private var watchers = 0
    private var loop: Task<Void, Never>?
    private var earlier: ProcessReading?
    private var earlierTicks: CPUTicks?
    /// Asked to close, and still open when the message said so.
    private var stuck: Request?
    private var removals = 0

    init(environment: AppEnvironment) {
        source = environment.monitor
    }

    /// Keeps the numbers current until the task that called it is cancelled. Several
    /// screens may watch: the readings are the same.
    func watch() async {
        watchers += 1
        if loop == nil { loop = Task { [weak self] in await self?.run() } }
        while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
        watchers -= 1
        guard watchers == 0 else { return }
        loop?.cancel()
        loop = nil
    }

    private func run() async {
        // What was read before nobody was looking says nothing about now.
        earlier = nil
        earlierTicks = nil
        cpuHistory = []
        while !Task.isCancelled {
            let isFirst = earlier == nil
            await read()
            try? await Task.sleep(for: isFirst ? firstInterval : interval)
        }
    }

    func read() async {
        let source = source
        let open = source.openApps()
        let paths = Dictionary(open.map { ($0.pid, $0.path) }, uniquingKeysWith: { first, _ in first })
        let (since, sinceTicks, removals) = (earlier, earlierTicks, removals)
        if let stuck, Self.targets(of: stuck, in: open).isEmpty {
            self.stuck = nil
            errorMessage = nil
        }
        // A long search elsewhere must not hold the numbers back.
        let found = await waiting {
            let processes = source.processes()
            let ticks = source.cpu()
            return (
                processes, ticks, source.memory(), ProcessSampler.apps(in: processes, since: since, openApps: paths)
            )
        }
        guard !Task.isCancelled else { return }
        earlier = found.0
        earlierTicks = found.1
        memory = found.2
        // An app closed meanwhile would come back to the list.
        guard removals == self.removals else { return }
        // Back on screen, what was there is better than rows without processor and energy.
        guard since != nil || !hasRead else { return }
        apps = found.3
        openApps = Dictionary(grouping: open, by: \.path)
        cpu = sinceTicks.flatMap { found.1?.use(since: $0) }
        if let cpu { cpuHistory = (cpuHistory + [cpu]).suffix(Self.historyLimit) }
        if since != nil { hasRead = true }
    }

    /// The Mac says how much energy each process spends. Not all of them do.
    var hasEnergy: Bool { apps.contains { $0.energy != nil } }

    /// Those that use the most, by `order`.
    func top(_ count: Int, by order: Order) -> [AppUse] {
        let sorted = apps.sorted {
            let (first, second) = (Self.value($0, order), Self.value($1, order))
            // The same order every time: rows that swap places are hard to read.
            return first == second ? $0.id < $1.id : first > second
        }
        return Array(sorted.prefix(count))
    }

    static func value(_ app: AppUse, _ order: Order) -> Double {
        switch order {
        case .memory: Double(app.memory)
        case .cpu: app.cpu ?? 0
        case .energy: app.energy ?? 0
        }
    }

    func name(_ app: AppUse) -> String { DisplayText.printable(openApps[app.id]?.first?.name ?? app.name) }

    func canQuit(_ app: AppUse) -> Bool { openApps[app.id]?.contains(where: \.canQuit) == true }

    /// The one worth closing when memory is short. Nothing when it is not.
    var heaviest: AppUse? {
        guard let memory, memory.pressure == .high || memory.pressure == .critical else { return nil }
        return top(apps.count, by: .memory).first { canQuit($0) && $0.memory >= memory.total / 10 }
    }

    /// What the question is about: the processes open when it was asked.
    struct Request: Identifiable {
        var app: AppUse
        var name: String
        var targets: [OpenApp]
        var id: AppUse.ID { app.id }
    }

    func request(_ app: AppUse) -> Request? {
        guard canQuit(app), !closing.contains(app.id) else { return nil }
        return Request(app: app, name: name(app), targets: (openApps[app.id] ?? []).filter(\.canQuit))
    }

    /// Asks the app to close, as Command-Q does. It may refuse, or ask to save first.
    func quit(_ request: Request) async {
        guard closing.insert(request.id).inserted else { return }
        defer { closing.remove(request.id) }
        errorMessage = nil
        stuck = nil
        // Another app may have taken the number of one that closed meanwhile.
        for app in stillOpen(request) { source.quit(app) }
        let limit = ContinuousClock.now + patience
        while !stillOpen(request).isEmpty, ContinuousClock.now < limit {
            try? await Task.sleep(for: .milliseconds(200))
        }
        guard stillOpen(request).isEmpty else {
            stuck = request
            errorMessage = "\(request.name) continua aberto. Veja se ele está perguntando se você quer salvar algo."
            return
        }
        removals += 1
        openApps[request.id] = nil
        apps.removeAll { $0.id == request.id }
    }

    private func stillOpen(_ request: Request) -> [OpenApp] {
        Self.targets(of: request, in: source.openApps())
    }

    private static func targets(of request: Request, in open: [OpenApp]) -> [OpenApp] {
        request.targets.filter { target in
            open.contains { $0.pid == target.pid && $0.startedAt == target.startedAt && $0.path == target.path }
        }
    }
}
