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
    public var processes: @Sendable () -> ProcessReading
    public var openApps: @MainActor @Sendable () -> [OpenApp]
    /// Asks the app to close, as Command-Q does. Never forces.
    public var quit: @MainActor @Sendable (OpenApp) -> Void

    public init(
        memory: @escaping @Sendable () -> MemoryUse?, cpu: @escaping @Sendable () -> CPUTicks?,
        processes: @escaping @Sendable () -> ProcessReading,
        openApps: @escaping @MainActor @Sendable () -> [OpenApp],
        quit: @escaping @MainActor @Sendable (OpenApp) -> Void
    ) {
        self.memory = memory
        self.cpu = cpu
        self.processes = processes
        self.openApps = openApps
        self.quit = quit
    }

    public static let live = MonitorSource(
        memory: { SystemSampler.memory() }, cpu: { SystemSampler.cpu() }, processes: { ProcessSampler.read() },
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
