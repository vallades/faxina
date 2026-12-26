import AppKit
import FaxinaCore
import ServiceManagement

/// What the app reaches outside itself, replaceable in tests.
public struct AppEnvironment: Sendable {
    public var scanConfig: @Sendable () throws -> Config
    /// Read again at the moment of acting, never remembered from the scan.
    public var applyConfig: @Sendable () throws -> Config
    public var plans: PlanStore
    public var history: HistoryStore
    /// Every removal that is not permanent goes through here.
    public var trash: Remover.Trash
    public var home: URL
    /// The external disks.
    public var volumes: @Sendable () -> [URL]
    /// Measured along with the home folder.
    public var applications: URL
    /// `/Library`.
    public var systemLibrary = URL(fileURLWithPath: "/Library", isDirectory: true)
    /// Where Homebrew keeps note of the apps it installed. `nil` for the usual places.
    public var caskrooms: [URL]?
    /// Every place where macOS knows an app with this identifier to be.
    public var appCopies: @Sendable (String) -> [String] = {
        NSWorkspace.shared.urlsForApplications(withBundleIdentifier: $0).map(\.path)
    }
    public var agents = LaunchControl.system
    /// What is known of the disk that holds an open folder.
    public var archiveVolume: @Sendable (Int32) -> ArchiveVolume? = { ArchiveVolume.read($0) }
    /// Where each external disk is, by its identifier.
    public var archiveDisks: @Sendable () -> [String: [String]] = { ArchiveVolume.connected() }
    public var archives: ArchiveStore
    public var assistants: AssistantStore
    public var suggestions: SuggestionStore
    /// The command line inside this app, for the assistants to open.
    public var commandLine: @Sendable () -> URL? = {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/faxina")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }
    /// The only use of the network.
    public var updates = UpdateFetcher.live
    /// Whether an agent was turned off in the system settings.
    public var isAgentBlocked: @Sendable (String) -> Bool = {
        SMAppService.statusForLegacyPlist(at: URL(fileURLWithPath: $0)) == .requiresApproval
    }
    /// Where developer tools are looked for. `nil` for the usual places.
    public var toolFolders: [String]?
    /// Of the disk of the home folder.
    public var space: @Sendable () -> DiskSpace?
    /// Whether an app with this bundle identifier is open.
    public var isRunning: @Sendable (String) -> Bool
    /// Asks it to close, as Command-Q does. Never forces.
    public var quit: @MainActor @Sendable (String) -> Void
    public var monitor: MonitorSource
    public var monitorHistory: MonitorHistory
    public var menuBar: MenuBarPreference
    public var alertPreference: AlertPreference
    public var alertStore: AlertStore
    public var noticePreference: NoticePreference
    public var notifier: Notifier
    public var schedulePreference: SchedulePreference
    public var loginItem: LoginItem
    /// Someone is using Faxina itself, or was until some minutes ago.
    public var isInUse: @MainActor @Sendable () -> Bool
    /// Changes when macOS forgets the permissions this app had.
    public var identity: @Sendable () -> String
    public var loadSettings: @Sendable () throws -> UserSettings
    public var saveSettings: @Sendable (_ new: UserSettings, _ previous: UserSettings) throws -> Void

    public init(
        scanConfig: @escaping @Sendable () throws -> Config,
        applyConfig: @escaping @Sendable () throws -> Config,
        plans: PlanStore,
        history: HistoryStore,
        trash: @escaping Remover.Trash,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        volumes: @escaping @Sendable () -> [URL] = { TrashScanner.mountedVolumes() },
        applications: URL = URL(fileURLWithPath: "/Applications", isDirectory: true),
        toolFolders: [String]? = nil,
        space: (@Sendable () -> DiskSpace?)? = nil,
        isRunning: @escaping @Sendable (String) -> Bool = { id in
            // The engine asks from another thread, while the main one is free to answer.
            let ask = { @Sendable in !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty }
            return Thread.isMainThread ? ask() : DispatchQueue.main.sync(execute: ask)
        },
        quit: @escaping @MainActor @Sendable (String) -> Void = {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: $0) { app.terminate() }
        },
        monitor: MonitorSource = .live,
        menuBar: MenuBarPreference = .live,
        alertPreference: AlertPreference = .live,
        noticePreference: NoticePreference = .live,
        notifier: Notifier = .live,
        schedulePreference: SchedulePreference = .live,
        loginItem: LoginItem = .live,
        isInUse: @escaping @MainActor @Sendable () -> Bool = { Presence.shared.isInUse },
        identity: @escaping @Sendable () -> String = { AppIdentity.current },
        loadSettings: @escaping @Sendable () throws -> UserSettings,
        saveSettings: @escaping @Sendable (UserSettings, UserSettings) throws -> Void
    ) {
        self.scanConfig = scanConfig
        self.applyConfig = applyConfig
        self.plans = plans
        self.history = history
        self.trash = trash
        self.home = home
        self.volumes = volumes
        self.applications = applications
        self.toolFolders = toolFolders
        self.space = space ?? { DiskSpace.read(at: home) }
        self.isRunning = isRunning
        self.quit = quit
        self.monitor = monitor
        self.menuBar = menuBar
        self.alertPreference = alertPreference
        self.noticePreference = noticePreference
        self.notifier = notifier
        self.schedulePreference = schedulePreference
        self.loginItem = loginItem
        self.isInUse = isInUse
        self.identity = identity
        // These follow the home folder, so that a test never writes in the real one.
        monitorHistory = MonitorHistory(fileURL: home.appendingPathComponent(".faxina/monitor.jsonl"))
        archives = ArchiveStore(fileURL: home.appendingPathComponent(".faxina/archives.json"))
        assistants = AssistantStore(fileURL: home.appendingPathComponent(".faxina/assistants.json"))
        suggestions = SuggestionStore(fileURL: home.appendingPathComponent(".faxina/suggestion.json"))
        alertStore = AlertStore(fileURL: home.appendingPathComponent(".faxina/alerts.json"))
        self.loadSettings = loadSettings
        self.saveSettings = saveSettings
    }

    /// The user's own configuration, history and Trash, as the command line uses them.
    public static let live = AppEnvironment(
        scanConfig: { try ConfigStore.load() },
        applyConfig: { try ConfigStore.loadForApply() },
        plans: PlanStore(),
        history: HistoryStore(),
        trash: Remover.systemTrash,
        loadSettings: { try ConfigStore.userSettings() },
        saveSettings: { try ConfigStore.saveUserSettings($0, replacing: $1) })
}

/// Errors quote file names and keys from the configuration: filtered like them.
func message(for error: any Error) -> String {
    DisplayText.printable((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
}
