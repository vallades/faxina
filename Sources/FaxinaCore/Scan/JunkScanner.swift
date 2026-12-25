import Foundation

public struct JunkScanResult: Sendable, Equatable {
    public var caches: CacheScanResult
    public var logs: [LogGroup]
    public var installers: [Installer]
    /// What was left out, of the three.
    public var skipped: [Skipped]

    public init(caches: CacheScanResult, logs: [LogGroup] = [], installers: [Installer] = [], skipped: [Skipped] = []) {
        self.caches = caches
        self.logs = logs
        self.installers = installers
        self.skipped = skipped
    }

    public var isEmpty: Bool { caches.items.isEmpty && logs.isEmpty && installers.isEmpty }
}

/// Looks for what apps leave behind: caches, old logs and old installers. Read only:
/// this type cannot remove anything.
public struct JunkScanner: Sendable {
    private let caches: CacheScanner
    private let logs: LogScanner
    private let installers: InstallerScanner

    /// `applications` are the folders where apps are installed.
    public init(config: Config, home: URL, applications: [URL]) throws {
        caches = try CacheScanner(config: config, home: home, applications: applications)
        logs = LogScanner(config: config, home: home)
        installers = InstallerScanner(config: config, home: home, applications: applications)
    }

    /// Throws `CancellationError` when the task is cancelled.
    public func scan(progress: (@Sendable (String) -> Void)? = nil) throws -> JunkScanResult {
        let caches = try caches.scan(progress: progress)
        progress?("Logs e relatórios de falhas")
        let logs = try logs.scan()
        progress?("Instaladores em Downloads")
        let installers = try installers.scan()
        return JunkScanResult(
            caches: caches, logs: logs.groups, installers: installers.installers,
            skipped: caches.skipped + logs.skipped + installers.skipped)
    }
}
