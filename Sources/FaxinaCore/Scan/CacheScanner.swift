import Darwin
import Foundation

/// What an app left in `~/Library/Caches`.
public struct CacheItem: Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case browser, app
    }

    public var ruleID: String
    public var name: String
    public var kind: Kind
    public var path: String
    /// The apps that write there. None may be open.
    public var bundleIDs: [String]
    /// `.delete` only when a rule says that the app creates it again; else `.trash`.
    public var action: ActionKind
    /// Where one of the apps is installed.
    public var appPath: String?
    /// Names of the installed ones among `bundleIDs`.
    public var appNames: [String: String]
    public var size: Int64
    public var identity: FileIdentity
    /// Anything that changed after this is not what was measured.
    public var seenAt: Date

    public var id: String { path }
}

public struct CacheScanResult: Sendable, Equatable {
    public var items: [CacheItem]
    public var skipped: [Skipped]
    /// Folders that could not be matched to an app, and stay as they are.
    public var unknown: Int

    public init(items: [CacheItem], skipped: [Skipped], unknown: Int) {
        self.items = items
        self.skipped = skipped
        self.unknown = unknown
    }
}

public enum CacheScanError: Error, Equatable, Sendable, LocalizedError {
    case isLink
    case isProtected
    case needsAccess
    case unreadable

    public var errorDescription: String? {
        switch self {
        case .isLink: "A pasta de caches é um link para outro lugar, então a Faxina não mexe nela."
        case .isProtected: "A pasta de caches está numa pasta protegida."
        case .needsAccess: "O macOS não deixou ler a pasta de caches. Dê o Acesso Total ao Disco à Faxina."
        case .unreadable: "Não foi possível ler a pasta de caches."
        }
    }
}

/// Looks for the caches of apps. Read only: this type cannot remove anything.
///
/// The only place it looks is `~/Library/Caches`, and the configuration can only take
/// folders out of it. macOS's own caches and the ones of Apple's apps are left out.
public struct CacheScanner: Sendable {
    let protectedPaths: [String]
    let minimumSize: Int64
    let rules: [CacheRule]
    let ownID: String?
    /// Physical form of `~/Library/Caches`.
    let root: [String]
    private let applications: [URL]
    private let exclusions: FileExclusions

    /// `applications` are the folders where apps are installed.
    public init(config: Config, home: URL, applications: [URL], minimumSize: Int64 = 1_000_000) throws {
        self.init(
            config: config, home: home, applications: applications, minimumSize: minimumSize,
            rules: try CacheRule.bundled())
    }

    init(
        config: Config, home: URL, applications: [URL], minimumSize: Int64, rules: [CacheRule],
        ownID: String? = Bundle.main.bundleIdentifier
    ) {
        protectedPaths = config.protectedPaths
        exclusions = FileExclusions(protectedPaths: config.protectedPaths, home: home)
        root = SafetyFS.canonical(SafetyFS.split(home.path)) + ["Library", "Caches"]
        self.applications = applications
        self.minimumSize = minimumSize
        self.rules = rules
        self.ownID = ownID
    }

    /// Throws `CancellationError` when the task is cancelled.
    public func scan(progress: (@Sendable (String) -> Void)? = nil) throws -> CacheScanResult {
        let names = try folders()
        let entries = entries(names)
        // One meter for all, so that what two of them share counts once.
        let meter = RealSizeMeter()
        var result = CacheScanResult(items: [], skipped: [], unknown: 0)
        for entry in entries {
            try Task.checkCancellation()
            progress?(entry.name)
            switch try measure(entry, meter) {
            case .item(let item): result.items.append(item)
            case .skipped(let reason):
                result.skipped.append(
                    Skipped(
                        path: path(of: entry), reason: reason,
                        unread: [Self.cannotRead, Self.cannotReadAll].contains(reason)))
            case .nothing: break
            }
        }
        result.items.sort { $0.size != $1.size ? $0.size > $1.size : $0.path < $1.path }
        let known = Set(entries.map { SafetyFS.folded($0.relative)[0] })
        result.unknown = names.count { !known.contains(SafetyFS.folded([$0])[0]) && !CacheEntry.isApple($0) }
        return result
    }

    /// Measures one of them again, after its app was closed. `nil` when there is nothing
    /// left to offer.
    public func refresh(_ item: CacheItem) throws -> CacheItem? {
        guard let entry = try entries().first(where: { path(of: $0) == item.path }),
            case .item(let found) = try measure(entry, RealSizeMeter())
        else { return nil }
        return found
    }

    /// Every folder that may be offered now, whether it exists or not.
    func entries() throws -> [CacheEntry] { entries(try folders()) }

    func path(of entry: CacheEntry) -> String { SafetyFS.join(root + entry.relative) }

    /// Why this folder must stay as it is, or `nil`. Asked by the scan and again right
    /// before removing.
    func reason(_ entry: CacheEntry) -> String? {
        let path = path(of: entry)
        do {
            try PathGuard(
                allowedRoots: [URL(fileURLWithPath: SafetyFS.join(root), isDirectory: true)],
                protectedPaths: protectedPaths.map { URL(fileURLWithPath: $0) }
            ).check(URL(fileURLWithPath: path, isDirectory: true))
        } catch GuardError.protectedPath {
            return "pasta protegida"
        } catch GuardError.symbolicLink {
            return "o caminho passa por um link"
        } catch GuardError.otherVolume {
            return "fica em outro disco"
        } catch {
            return "não está mais onde deveria"
        }
        guard case .success(let info) = SafetyFS.lstat(path), info.isDirectory else { return "não é uma pasta" }
        // What is deleted for good is searched whole.
        return personalData(path, levels: entry.action == .delete ? .max : 3)
    }

    private static let cannotRead = "não foi possível ler a pasta"
    private static let cannotReadAll = "não foi possível ler tudo o que há nela"

    /// Files where browsers keep passwords, history and the like. None belongs in a
    /// cache: a profile kept there by hand must not be taken for one.
    private static let personalFiles: Set<String> = [
        "login data", "login data for account", "history", "bookmarks", "cookies", "web data", "local state",
        "preferences", "logins.json", "key4.db", "places.sqlite", "cookies.sqlite", "formhistory.sqlite", ".git", "prefs.js", "cert9.db",
        "sessionstore.jsonlz4", "history.db", "indexeddb", "local storage",
    ]

    /// Why it may hold more than a cache, or `nil`. Three levels reach a profile in
    /// `Firefox/Profiles/<profile>`.
    private func personalData(_ path: String, levels: Int) -> String? {
        var level = [path]
        var depth = 0
        while !level.isEmpty, depth < levels {
            depth += 1
            var next: [String] = []
            for folder in level {
                let descriptor = open(folder, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
                guard descriptor >= 0 else {
                    // Removed meanwhile, as caches are all the time.
                    if errno == ENOENT, folder != path { continue }
                    return Self.cannotReadAll
                }
                defer { close(descriptor) }
                let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 * 1024, alignment: 8)
                defer { buffer.deallocate() }
                var found = false
                let listed = AttributeReader.forEachEntry(of: descriptor, buffer: buffer) { entry in
                    if Self.personalFiles.contains(entry.name.lowercased()) { found = true }
                    if entry.isDirectory { next.append(folder + "/" + entry.name) }
                }
                if found { return "parece guardar dados pessoais, e não só cache" }
                if !listed { return Self.cannotReadAll }
            }
            level = next
        }
        return nil
    }

    private func folders() throws -> [String] {
        let path = SafetyFS.join(root)
        guard !exclusions.isProtected(downTo: root) else { throw CacheScanError.isProtected }
        let descriptor = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard descriptor >= 0 else {
            switch errno {
            case ENOENT: return []
            case ELOOP: throw CacheScanError.isLink
            case EPERM, EACCES: throw CacheScanError.needsAccess
            default: throw CacheScanError.unreadable
            }
        }
        defer { close(descriptor) }
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 * 1024, alignment: 8)
        defer { buffer.deallocate() }
        var names: [String] = []
        guard AttributeReader.forEachEntry(of: descriptor, buffer: buffer, { if $0.isDirectory { names.append($0.name) } })
        else { throw CacheScanError.unreadable }
        return names
    }

    private func entries(_ names: [String]) -> [CacheEntry] {
        CacheEntry.all(
            rules: rules, apps: InstalledApp.all(in: applications, exclusions), names: names, excluding: ownID)
    }

    private enum Finding {
        case item(CacheItem)
        case skipped(String)
        case nothing
    }

    private func measure(_ entry: CacheEntry, _ meter: RealSizeMeter) throws -> Finding {
        let path = path(of: entry)
        if case .failure(let error) = SafetyFS.lstat(path), error.isMissing { return .nothing }
        if let reason = reason(entry) { return .skipped(reason) }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        // Before measuring: what changes meanwhile shows as changed.
        let now = Date()
        guard let identity = try? PathGuard.identity(of: url),
            let size = try? meter.measure(url, isCancelled: { Task.isCancelled })
        else { return .skipped(Self.cannotRead) }
        try Task.checkCancellation()
        guard size.errors == 0 else { return .skipped(Self.cannotReadAll) }
        guard size.otherVolumes == 0 else { return .skipped("há outro disco montado dentro dela") }
        guard size.real >= minimumSize else { return .nothing }
        return .item(
            CacheItem(
                ruleID: entry.ruleID, name: entry.name, kind: entry.kind, path: path, bundleIDs: entry.bundleIDs,
                action: entry.action, appPath: entry.appPath,
                appNames: entry.appNames, size: size.real, identity: identity, seenAt: now))
    }
}
