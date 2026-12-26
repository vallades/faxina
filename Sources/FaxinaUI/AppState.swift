import Observation
import SwiftUI

/// The models shared by the screens.
@MainActor @Observable
public final class AppState {
    public let cleanup: CleanupModel
    public let junk: JunkModel
    public let tools: ToolsModel
    public let uninstall: UninstallModel
    public let launchItems: LaunchItemsModel
    public let updates: UpdatesModel
    public let archive: ArchiveModel
    public let files: LargeFilesModel
    public let duplicates: DuplicatesModel
    public let downloads: LargeFilesModel
    public let trash: TrashModel
    public let disk: DiskModel
    public let smart: SmartScanModel
    public let monitor: MonitorModel
    public let battery: BatteryModel
    public let network: NetworkModel
    public let menuBar: MenuBarModel
    public let alerts: AlertsModel
    public let notices: NoticesModel
    public let schedule: ScheduleModel
    public let loginItem: LoginItemModel
    public let settings: SettingsModel
    public let assistants: AssistantsModel
    public let history: HistoryModel
    let rounds = Rounds()
    /// Something is being removed: not the time to quit or to change protections.
    public var isActing: Bool { cleanup.isCleaning || junk.isCleaning || tools.isCleaning || isMovingFiles || isChangingItem || archive.isRemoving }
    /// Also what must not be cut short, though it removes nothing.
    public var isBusy: Bool { isActing || archive.isCopying }
    public var isUninstalling: Bool { uninstall.isMoving }
    public var isChangingItem: Bool { launchItems.changing != nil }
    public var isMovingFiles: Bool { uninstall.isMoving || movers.contains(where: \.isMoving) }
    /// Every screen that moves personal files.
    private var movers: [FileMoveModel] { [files, duplicates, downloads] }
    var section: Screen = .home
    var settingsTab = SettingsTab.general
    /// Brings the window to the front, creating it if it was closed.
    @ObservationIgnored public var openWindow: () -> Void = {}
    /// The first run screen, also reachable from the settings.
    var showingOnboarding = false

    public init(environment: AppEnvironment = .live) {
        cleanup = CleanupModel(environment: environment)
        junk = JunkModel(environment: environment)
        tools = ToolsModel(environment: environment)
        uninstall = UninstallModel(environment: environment)
        launchItems = LaunchItemsModel(environment: environment)
        updates = UpdatesModel(environment: environment)
        archive = ArchiveModel(environment: environment)
        files = LargeFilesModel(environment: environment)
        duplicates = DuplicatesModel(environment: environment)
        downloads = LargeFilesModel(environment: environment, place: .downloads)
        trash = TrashModel(environment: environment)
        disk = DiskModel(environment: environment)
        smart = SmartScanModel(
            environment: environment, cleanup: cleanup, junk: junk, files: files, duplicates: duplicates, trash: trash)
        monitor = MonitorModel(environment: environment)
        battery = BatteryModel(environment: environment)
        network = NetworkModel(environment: environment)
        menuBar = MenuBarModel(environment: environment)
        alerts = AlertsModel(environment: environment)
        notices = NoticesModel(environment: environment, alerts: alerts)
        schedule = ScheduleModel(environment: environment, smart: smart)
        loginItem = LoginItemModel(environment: environment)
        settings = SettingsModel(environment: environment)
        assistants = AssistantsModel(environment: environment)
        history = HistoryModel(environment: environment)
        // Results from before a change of folders or protections are stale.
        settings.onChange = { [weak self] in
            guard let self else { return }
            cleanup.reset()
            junk.reset()
            tools.reset()
            uninstall.reset()
            launchItems.reset()
            updates.reset()
            archive.reset()
            movers.forEach { $0.reset() }
            trash.reset()
            alerts.forgetTrash()
            disk.reset()
            smart.reset()
            schedule.markSeen()
            schedule.readCoverage()
        }
        settings.isLocked = { [weak self] in self?.isActing == true }
        // Only one screen removes at a time. None is acting when it asks.
        smart.isBlocked = { [weak self] in self?.isActing == true }
        cleanup.isBlocked = { [weak self] in self?.isActing == true }
        cleanup.onCleaned = { [weak self] in self?.noteRemoval() }
        junk.isBlocked = { [weak self] in self?.isActing == true }
        tools.isBlocked = { [weak self] in self?.isActing == true }
        // What the tools clean does not go to the Trash.
        tools.onCleaned = { [weak self] in self?.disk.noteRemoval() }
        uninstall.isBlocked = { [weak self] in self?.isActing == true }
        uninstall.onMoved = { [weak self] gone in
            if !gone.isEmpty { self?.noteRemoval() }
            self?.junk.note(gone: gone)
        }
        archive.isBlocked = { [weak self] in self?.isActing == true }
        archive.onMoved = { [weak self] path in
            guard let self else { return }
            noteRemoval()
            junk.note(gone: [path])
            movers.forEach { $0.note(gone: [path]) }
        }
        let known = KnownCopies()
        junk.known = known
        junk.onCleaned = { [weak self] gone in
            if !gone.isEmpty { self?.noteRemoval() }
            self?.movers.forEach { $0.note(gone: gone) }
        }
        for mover in movers {
            mover.isBlocked = { [weak self] in self?.isActing == true }
            mover.known = known
            mover.onMoved = { [weak self, weak mover] gone in
                guard let self else { return }
                if !gone.isEmpty { noteRemoval() }
                junk.note(gone: gone)
                for other in movers where other !== mover { other.note(gone: gone) }
            }
        }
        schedule.isBlocked = { [weak self] in self?.isActing ?? true }
        schedule.onSeen = { [weak self] in self?.notices.withdrawOld() }
        notices.finishedScan = { [weak self] in self?.finishedScan }
        alerts.isBlocked = { [weak self] in self?.isActing == true }
        trash.onMeasured = { [weak self] in self?.alerts.note(trash: $0, measuredAt: $1) }
        rounds.work = { [weak self] in await self?.goAround() }
        settings.load()
        showingOnboarding = settings.needsOnboarding
    }
}

extension AppState {
    /// From here on something runs once a minute, with or without a window.
    public func start() {
        notices.withdrawOld()
        rounds.start()
    }

    /// The free space, the record of the day and the alerts.
    func goAround() async {
        await disk.refreshSpace()
        // Before the record of the day, which may wait on another program.
        await checkAlerts()
        await notices.tell()
        await schedule.check()
        // Also counts the days when only the icon was there.
        await battery.noteToday()
    }

    /// From a click on a notification.
    public func open(notice id: String) {
        showingOnboarding = false
        section = NoticesModel.screen(for: id)
        if section == .settings { settingsTab = .alerts }
    }

    func openSettings(_ tab: SettingsTab) {
        settingsTab = tab
        section = .settings
    }

    /// A scheduled scan that nobody saw yet and that found something to clean: with
    /// nothing, there is nothing to interrupt anyone for.
    var finishedScan: Date? { smart.total > 0 ? schedule.unseen : nil }

    /// The alerts, and what the schedule has to say.
    var waitingCount: Int {
        alerts.visible.count + (finishedScan == nil ? 0 : 1) + (schedule.needsScan ? 1 : 0)
    }

    func checkAlerts() async {
        await alerts.check(space: disk.space, capacity: battery.health?.capacity ?? battery.days.last?.capacity)
    }

    /// What was measured of the disk and of the Trash is no longer how they are.
    private func noteRemoval() {
        disk.noteRemoval()
        trash.noteRemoval()
    }

    /// From the smart scan to the question of "Lixo e caches". Nothing is cleaned here:
    /// that takes the confirmation of that screen.
    func reviewJunk() async {
        section = .junk
        await junk.review()
    }
}

/// The screens that work today. The others are listed in the sidebar, disabled.
enum Screen: String, CaseIterable {
    case home, smartScan, projects, tools, junk, trash, downloads, largeFiles, duplicates, diskMap, archive, uninstall, launchItems, updates, live, battery, network
    case alerts, history, settings
}
