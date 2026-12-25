import FaxinaCore
import Foundation
import Observation

/// Folders to scan, protected folders and idle days. Every change is saved at once.
@MainActor @Observable
public final class SettingsModel {
    public private(set) var settings: UserSettings?
    public var errorMessage: String?

    private let environment: AppEnvironment
    /// Called after a change reaches the disk.
    public var onChange: (() -> Void)?
    /// True while a cleaning runs: it holds the configuration it started with,
    /// so a protection added now would not reach it.
    public var isLocked: () -> Bool = { false }

    public init(environment: AppEnvironment = .live) {
        self.environment = environment
    }

    public func load() {
        do {
            settings = try environment.loadSettings()
            errorMessage = nil
        } catch {
            settings = nil
            errorMessage = message(for: error)
        }
    }

    /// No folder to look at yet: the first run screen.
    public var needsOnboarding: Bool {
        settings?.roots.isEmpty ?? false
    }

    public func addRoots(_ urls: [URL]) {
        change { settings in
            for path in urls.map(\.standardizedFileURL.path) where !settings.roots.contains(path) {
                settings.roots.append(path)
            }
        }
    }

    public func addFileRoots(_ urls: [URL]) {
        change { settings in
            for path in urls.map(\.standardizedFileURL.path) where !settings.fileRoots.contains(path) {
                settings.fileRoots.append(path)
            }
        }
    }

    public func removeFileRoot(_ path: String) {
        change { $0.fileRoots.removeAll { $0 == path } }
    }

    public func addProtected(_ urls: [URL]) {
        change { settings in
            for path in urls.map(\.standardizedFileURL.path) where !settings.protectedPaths.contains(path) {
                settings.protectedPaths.append(path)
            }
        }
    }

    public func removeRoot(_ path: String) {
        change { $0.roots.removeAll { $0 == path } }
    }

    /// Widens what can be removed: the screen asks before calling this.
    public func removeProtected(_ path: String) {
        change { $0.protectedPaths.removeAll { $0 == path } }
    }

    public func setIdleDays(_ days: Int) {
        change { $0.idleDays = max(days, 0) }
    }

    private func change(_ edit: (inout UserSettings) -> Void) {
        guard let previous = settings else { return }
        var next = previous
        edit(&next)
        guard next != previous else { return }
        guard !isLocked() else {
            errorMessage = "Espere terminar o que está em andamento para mudar os ajustes."
            return
        }
        do {
            try environment.saveSettings(next, previous)
            load()
            onChange?()
        } catch {
            // Show what the file really says, then why the change was refused.
            load()
            errorMessage = message(for: error)
        }
    }
}
