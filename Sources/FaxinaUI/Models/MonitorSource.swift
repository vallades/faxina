import AppKit
import FaxinaCore

/// An app with windows, as macOS lists it.
public struct OpenApp: Sendable, Equatable {
    public var pid: Int32
    /// With `pid`, tells it from a later process with the same number.
    public var startedAt: UInt64
    public var path: String
    public var name: String
    /// Not the Finder, which macOS keeps open, nor Faxina itself.
    public var canQuit: Bool

    public init(pid: Int32, startedAt: UInt64, path: String, name: String, canQuit: Bool) {
        self.pid = pid
        self.startedAt = startedAt
        self.path = path
        self.name = name
        self.canQuit = canQuit
    }
}

/// Where the monitor gets its numbers, replaceable in tests.
public struct MonitorSource: Sendable {
    public var memory: @Sendable () -> MemoryUse?
    public var cpu: @Sendable () -> CPUTicks?
    /// After the reading given, if any.
    public var processes: @Sendable (ProcessReading?) -> ProcessReading
    /// `nil` without a battery.
    public var charge: @Sendable () -> BatteryCharge?
    /// Slow: more than a second.
    public var health: @Sendable () -> BatteryHealth?
    public var networkTotal: @Sendable () -> NetworkTotal?
    /// Takes as many seconds as asked for.
    public var networkFlows: @Sendable (Int) -> [NetworkFlow]?
    public var path: @Sendable (Int32) -> String?
    public var openApps: @MainActor @Sendable () -> [OpenApp]
    /// Asks the app to close, as Command-Q does. Never forces.
    public var quit: @MainActor @Sendable (OpenApp) -> Void

    public init(
        memory: @escaping @Sendable () -> MemoryUse?, cpu: @escaping @Sendable () -> CPUTicks?,
        processes: @escaping @Sendable (ProcessReading?) -> ProcessReading,
        charge: @escaping @Sendable () -> BatteryCharge? = { nil },
        health: @escaping @Sendable () -> BatteryHealth? = { nil },
        networkTotal: @escaping @Sendable () -> NetworkTotal? = { nil },
        networkFlows: @escaping @Sendable (Int) -> [NetworkFlow]? = { _ in nil },
        path: @escaping @Sendable (Int32) -> String? = { _ in nil },
        openApps: @escaping @MainActor @Sendable () -> [OpenApp],
        quit: @escaping @MainActor @Sendable (OpenApp) -> Void
    ) {
        self.memory = memory
        self.cpu = cpu
        self.processes = processes
        self.charge = charge
        self.health = health
        self.networkTotal = networkTotal
        self.networkFlows = networkFlows
        self.path = path
        self.openApps = openApps
        self.quit = quit
    }

    public static let live = MonitorSource(
        memory: { SystemSampler.memory() }, cpu: { SystemSampler.cpu() }, processes: { ProcessSampler.read(after: $0) },
        charge: { BatteryReader.charge() }, health: { BatteryReader.health() },
        networkTotal: { NetworkSampler.total() }, networkFlows: { NetworkSampler.flows(during: $0) },
        path: { ProcessSampler.path(of: $0) },
        openApps: {
            NSWorkspace.shared.runningApplications.compactMap { app in
                guard app.activationPolicy == .regular, let path = app.bundleURL?.path,
                    let startedAt = ProcessSampler.startTime(of: app.processIdentifier)
                else { return nil }
                let isFixed = app.bundleIdentifier == "com.apple.finder" || app.processIdentifier == getpid()
                return OpenApp(
                    pid: app.processIdentifier, startedAt: startedAt, path: path,
                    name: app.localizedName ?? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent,
                    canQuit: !isFixed)
            }
        },
        quit: { app in
            // The last look at who has that number now.
            guard ProcessSampler.startTime(of: app.pid) == app.startedAt else { return }
            NSRunningApplication(processIdentifier: app.pid)?.terminate()
        })
}

/// For what waits on another program: the threads of `Task` are as few as the cores, and
/// this does not hold one of them.
func waiting<Value: Sendable>(for work: @escaping @Sendable () -> Value) async -> Value {
    await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .utility).async { continuation.resume(returning: work()) }
    }
}
