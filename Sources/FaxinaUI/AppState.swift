import Observation
import SwiftUI

/// The models shared by the screens.
@MainActor @Observable
public final class AppState {
    public let cleanup: CleanupModel
    public let files: LargeFilesModel
    public let duplicates: DuplicatesModel
    public let downloads: LargeFilesModel
    public let trash: TrashModel
    public let settings: SettingsModel
    public let history: HistoryModel
    /// Something is being removed: not the time to quit or to change protections.
    public var isActing: Bool { cleanup.isCleaning || isMovingFiles }
    public var isMovingFiles: Bool { movers.contains(where: \.isMoving) }
    /// Every screen that moves personal files.
    private var movers: [FileMoveModel] { [files, duplicates, downloads] }
    var section: Screen = .projects
    /// The first run screen, also reachable from the settings.
    var showingOnboarding = false

    public init(environment: AppEnvironment = .live) {
        cleanup = CleanupModel(environment: environment)
        files = LargeFilesModel(environment: environment)
        duplicates = DuplicatesModel(environment: environment)
        downloads = LargeFilesModel(environment: environment, place: .downloads)
        trash = TrashModel(environment: environment)
        settings = SettingsModel(environment: environment)
        history = HistoryModel(environment: environment)
        // Results from before a change of folders or protections are stale.
        settings.onChange = { [weak self] in
            guard let self else { return }
            cleanup.reset()
            movers.forEach { $0.reset() }
            trash.reset()
        }
        settings.isLocked = { [weak self] in self?.isActing == true }
        // Only one screen removes at a time. None is acting when it asks.
        cleanup.isBlocked = { [weak self] in self?.isActing == true }
        for mover in movers {
            mover.isBlocked = { [weak self] in self?.isActing == true }
            mover.onMoved = { [weak self, weak mover] gone, left in
                guard let self else { return }
                mover?.noteCopies(gone: gone, left: left)
                for other in movers where other !== mover { other.note(gone: gone, left: left) }
            }
        }
        settings.load()
        showingOnboarding = settings.needsOnboarding
    }
}

/// The screens that work today. The others are listed in the sidebar, disabled.
enum Screen: String, CaseIterable {
    case projects, trash, downloads, largeFiles, duplicates, history, settings
}
