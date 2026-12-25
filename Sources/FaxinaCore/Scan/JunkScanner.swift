import Foundation

public struct JunkScanResult: Sendable, Equatable {
    public var caches: CacheScanResult
    public var logs: [LogGroup]
    public var installers: [Installer]
    /// Why no cache could be looked at. The other two do not depend on it.
    public var cacheError: CacheScanError?
    /// What was left out, of the three.
    public var skipped: [Skipped]

    public init(
        caches: CacheScanResult, logs: [LogGroup] = [], installers: [Installer] = [], skipped: [Skipped] = [],
        cacheError: CacheScanError? = nil
    ) {
        self.caches = caches
        self.logs = logs
        self.installers = installers
        self.skipped = skipped
        self.cacheError = cacheError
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
        var cacheError: CacheScanError?
        var caches = CacheScanResult(items: [], skipped: [], unknown: 0)
        do {
            caches = try self.caches.scan(progress: progress)
        } catch let error as CacheScanError {
            cacheError = error
        }
        progress?("Logs e relatórios de falhas")
        let logs = try logs.scan()
        progress?("Instaladores em Downloads")
        let installers = try installers.scan()
        return JunkScanResult(
            caches: caches, logs: logs.groups, installers: installers.installers,
            skipped: caches.skipped + logs.skipped + installers.skipped, cacheError: cacheError)
    }
}
