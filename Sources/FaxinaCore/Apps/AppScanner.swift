import Foundation

/// Something an app left outside itself.
public struct Leftover: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable, CaseIterable {
        case data, container, group, preferences, cache, web, logs, state, scripts, agent
    }

    public var path: String
    public var kind: Kind
    public var isFolder: Bool
    /// It carries the identifier of the app. Otherwise only the name matches, or others
    /// may use it too.
    public var isCertain: Bool
    public var size: Int64
    public var identity: FileIdentity
    /// Anything that changed after this is not what was measured.
    public var seenAt: Date
    /// Of an agent.
    var label: String?

    public var id: String { path }
}

/// An app that may be taken out, with what it left around.
public struct AppItem: Sendable, Equatable, Identifiable {
    public var app: AppEntry
    public var size: Int64
    /// `nil` when the app itself is no longer there.
    public var identity: FileIdentity?
    public var seenAt: Date
    public var leftovers: [Leftover]
    /// What looks like its own and stays, and why.
    public var kept: [Skipped]

    public var id: String { app.path }
    public var isGone: Bool { identity == nil }
}

public struct AppScanResult: Sendable, Equatable {
    /// Largest first.
    public var items: [AppItem]
    /// Without Full Disk Access, what sandboxed apps keep is not looked at.
    public var isLimited: Bool
    /// A protected folder of apps was not looked at.
    public var isProtected = false
}

/// Looks for installed apps and their leftovers. Read only: this type cannot remove
/// anything.
///
/// The places are fixed here. Neither the configuration nor an app can add one; the
/// configuration can only take some out.
public struct AppScanner: Sendable {
    let config: Config
    let catalog: AppCatalog
    private let home: [String]
    private let ownID: String?
    private let exclusions: FileExclusions
    /// Every place where macOS knows an app with this identifier to be.
    private let copies: @Sendable (String) -> [String]
    private let hasFullAccess: @Sendable () -> Bool

    public init(
        config: Config, home: URL, applications: [URL], systemLibrary: URL = URL(fileURLWithPath: "/Library"),
        caskrooms: [URL]? = nil, copies: @escaping @Sendable (String) -> [String],
        ownID: String? = Bundle.main.bundleIdentifier, hasFullAccess: (@Sendable () -> Bool)? = nil
    ) {
        self.config = config
        self.ownID = ownID
        self.copies = copies
        let home = SafetyFS.canonical(SafetyFS.split(home.path))
        self.home = home
        let exclusions = FileExclusions(
            protectedPaths: config.protectedPaths, home: URL(fileURLWithPath: SafetyFS.join(home)))
        self.exclusions = exclusions
        self.hasFullAccess = hasFullAccess ?? { DiskScanner.hasFullAccess(home: home, exclusions) }
        catalog = AppCatalog(
            applications: applications, systemLibrary: systemLibrary,
            caskrooms: caskrooms ?? AppCatalog.standardCaskrooms, exclusions: exclusions)
    }

    /// Throws `CancellationError` when the task is cancelled.
    public func scan(progress: (@Sendable (String) -> Void)? = nil) throws -> AppScanResult {
        let entries = catalog.entries()
        let hasAccess = hasFullAccess()
        var result = AppScanResult(items: [], isLimited: !hasAccess, isProtected: catalog.isProtected)
        for entry in entries where isOffered(entry) {
            try Task.checkCancellation()
            progress?(entry.name)
            if let item = try item(entry, among: entries, hasAccess) { result.items.append(item) }
        }
        result.items.sort { $0.total != $1.total ? $0.total > $1.total : $0.app.path < $1.app.path }
        return result
    }

    /// The same app as it is now. When it is no longer there, only what it left, unless
    /// it is installed somewhere else. `nil` when there is nothing left to offer.
    /// - Parameter measures: without it every size is zero, and the answer takes less.
    public func refresh(_ app: AppEntry, measures: Bool = true) throws -> AppItem? {
        let entries = catalog.entries()
        if let now = entries.first(where: { $0.path == app.path }) {
            guard now.bundleID == app.bundleID, isOffered(now) else { return nil }
            return try item(now, among: entries, hasFullAccess(), measures: measures)
        }
        guard case .failure(let error) = SafetyFS.lstat(app.path), error.isMissing, isOffered(app) else { return nil }
        let found = try leftovers(of: app, among: entries, hasFullAccess(), measures: measures)
        guard !found.items.isEmpty else { return nil }
        return AppItem(app: app, size: 0, identity: nil, seenAt: Date(), leftovers: found.items, kept: found.kept)
    }

    /// Why this app must stay where it is, or `nil`.
    func reason(_ app: AppEntry) -> String? {
        switch app.block {
        case .systemParts?: return "instala partes no sistema, então use o desinstalador do fabricante"
        case .strangeID?: return "o identificador dele não é confiável"
        case nil: break
        }
        if app.needsFinder { return "o macOS só deixa mover este app com a senha de administrador, pelo Finder" }
        return Self.reason(
            app.path, in: catalog.applications.map { SafetyFS.join(SafetyFS.canonical(SafetyFS.split($0.path))) },
            config.protectedPaths, exclusions)
    }

    private func isOffered(_ app: AppEntry) -> Bool {
        !app.isApple && app.bundleID.lowercased() != ownID?.lowercased()
    }

    private func item(
        _ app: AppEntry, among entries: [AppEntry], _ hasAccess: Bool, measures: Bool = true
    ) throws -> AppItem? {
        // Before measuring: what changes meanwhile shows as changed.
        let now = Date()
        let url = URL(fileURLWithPath: app.path, isDirectory: true)
        guard let identity = try? PathGuard.identity(of: url),
            let size = measures ? try? RealSizeMeter().measure(url, isCancelled: { Task.isCancelled }).real : 0
        else {
            try Task.checkCancellation()
            return nil
        }
        try Task.checkCancellation()
        let found = try leftovers(of: app, among: entries, hasAccess, measures: measures)
        return AppItem(
            app: app, size: size, identity: identity, seenAt: now, leftovers: found.items, kept: found.kept)
    }

    // MARK: - Leftovers

    private struct Place {
        var kind: Leftover.Kind
        /// Below `~/Library`.
        var relative: [String]
        var isFolder: Bool
        var isCertain = true
        var label: String?
    }

    /// What the identifiers name, whether it exists or not.
    private static func places(id: String) -> [Place] {
        [
            Place(kind: .data, relative: ["Application Support", id], isFolder: true),
            Place(kind: .preferences, relative: ["Preferences", id + ".plist"], isFolder: false),
            Place(kind: .cache, relative: ["Caches", id], isFolder: true),
            // Where a common updater keeps what it downloads.
            Place(kind: .cache, relative: ["Caches", id + ".ShipIt"], isFolder: true),
            Place(kind: .web, relative: ["HTTPStorages", id], isFolder: true),
            Place(kind: .web, relative: ["HTTPStorages", id + ".binarycookies"], isFolder: false),
            Place(kind: .web, relative: ["Cookies", id + ".binarycookies"], isFolder: false),
            Place(kind: .web, relative: ["WebKit", id], isFolder: true),
            Place(kind: .logs, relative: ["Logs", id], isFolder: true),
            Place(kind: .state, relative: ["Saved Application State", id + ".savedState"], isFolder: true),
            Place(kind: .scripts, relative: ["Application Scripts", id], isFolder: true),
        ]
    }

    private func leftovers(
        of app: AppEntry, among entries: [AppEntry], _ hasAccess: Bool, measures: Bool
    ) throws -> (items: [Leftover], kept: [Skipped]) {
        guard app.block != .strangeID else { return ([], []) }
        var kept: [Skipped] = []
        let others = entries.filter { $0.path != app.path }
        let taken = Set(others.flatMap { $0.ids + $0.carried }.map { $0.lowercased() })
        let library = SafetyFS.join(home + ["Library"])

        // Another copy uses the same folders.
        let ids = app.ids.filter { id in
            let elsewhere = others.first { ($0.ids + $0.carried).contains { $0.lowercased() == id.lowercased() } }?.path
                ?? copies(id).first { !isInside($0, app.path) && !$0.contains("/.Trash/") }
            guard let elsewhere else { return true }
            kept.append(Skipped(path: elsewhere, reason: "também usa os dados de \(id), então eles ficam"))
            return false
        }

        var places = ids.flatMap(Self.places)
        for name in names(library + "/Preferences/ByHost") {
            // `<identifier>.<this Mac>.plist`
            let parts = (name as NSString).deletingPathExtension
            let owner = (parts as NSString).deletingPathExtension
            guard name.hasSuffix(".plist"), UUID(uuidString: (parts as NSString).pathExtension) != nil,
                ids.contains(where: { $0.lowercased() == owner.lowercased() })
            else { continue }
            places.append(Place(kind: .preferences, relative: ["Preferences", "ByHost", name], isFolder: false))
        }
        agents(of: app, ids: ids, others: others, &places, &kept)
        // Without the access, macOS would ask about each app.
        if hasAccess {
            places += ids.map { Place(kind: .container, relative: ["Containers", $0], isFolder: true) }
            let shared = Set(others.flatMap(\.groups).map { $0.lowercased() })
            for group in app.groups {
                let relative = ["Group Containers", group]
                guard !shared.contains(group.lowercased()) else {
                    if exists(relative) { kept.append(Skipped(path: path(relative), reason: "outro app instalado também usa")) }
                    continue
                }
                // It exists to be shared, and who shares it may not be in the catalog.
                places.append(Place(kind: .group, relative: relative, isFolder: true, isCertain: false))
            }
        }
        // Only the name matches.
        let otherNames = Set(others.flatMap(\.names).map { SafetyFS.folded([$0])[0] })
        for name in app.names where !taken.contains(name.lowercased()) {
            let isTaken = otherNames.contains(SafetyFS.folded([name])[0])
            for (kind, folder) in [(Leftover.Kind.data, "Application Support"), (.cache, "Caches"), (.logs, "Logs")] {
                guard !isTaken else {
                    if exists([folder, name]) {
                        kept.append(Skipped(path: path([folder, name]), reason: "outro app instalado tem o mesmo nome"))
                    }
                    continue
                }
                places.append(Place(kind: kind, relative: [folder, name], isFolder: true, isCertain: false))
            }
        }

        var items: [Leftover] = []
        var seen = Set<SafetyFS.ID>()
        for place in places {
            try Task.checkCancellation()
            let path = path(place.relative)
            guard case .success(let info) = SafetyFS.lstat(path) else { continue }
            guard seen.insert(info.id).inserted else { continue }
            if let reason = reason(leftover: path, isFolder: place.isFolder) {
                kept.append(Skipped(path: path, reason: reason))
                continue
            }
            let now = Date()
            guard let identity = try? PathGuard.identity(of: URL(fileURLWithPath: path)), let size = measures ? size(path, place.isFolder) : 0
            else {
                try Task.checkCancellation()
                kept.append(Skipped(path: path, reason: "não foi possível ler tudo o que há nela", unread: true))
                continue
            }
            items.append(
                Leftover(
                    path: path, kind: place.kind, isFolder: place.isFolder, isCertain: place.isCertain, size: size,
                    identity: identity, seenAt: now, label: place.label))
        }
        return (items, kept)
    }

    /// Only an agent whose program is inside the app goes with it, and only when nothing
    /// else answers by the same label: it is by the label that it is stopped.
    private func agents(
        of app: AppEntry, ids: [String], others: [AppEntry], _ places: inout [Place], _ kept: inout [Skipped]
    ) {
        let mine = SafetyFS.join(home + ["Library", "LaunchAgents"])
        let everyone = catalog.systemLibrary.path + "/LaunchAgents"
        let files = [mine, everyone].flatMap { folder in
            names(folder).filter { $0.lowercased().hasSuffix(".plist") }.map { (folder: folder, name: $0) }
        }
        var labels: [String: Int] = [:]
        for file in files {
            if let label = LaunchControl.read(file.folder + "/" + file.name)?["Label"] as? String { labels[label, default: 0] += 1 }
        }
        for file in files where file.folder == mine {
            let path = mine + "/" + file.name
            guard let job = LaunchControl.Job(contentsOf: path), job.isInside(app.path) else {
                if isAbout(app, ids, path), !others.contains(where: { isAbout($0, $0.ids, path) }) {
                    kept.append(Skipped(path: path, reason: "fala deste app, mas o que ele abre fica fora do app"))
                }
                continue
            }
            guard !LaunchControl.isOfTheSystem(job.label), labels[job.label] == 1 else {
                kept.append(Skipped(path: path, reason: "usa o mesmo nome de outro item, e parar um pararia o outro"))
                continue
            }
            places.append(Place(kind: .agent, relative: ["LaunchAgents", file.name], isFolder: false, label: job.label))
        }
    }

    /// By its name, or because it mentions the app.
    private func isAbout(_ app: AppEntry, _ ids: [String], _ path: String) -> Bool {
        let plist = LaunchControl.read(path) ?? [:]
        let names = [((path as NSString).lastPathComponent as NSString).deletingPathExtension, plist["Label"] as? String ?? ""]
        if names.contains(where: { name in
            ids.contains { name.lowercased() == $0.lowercased() || name.lowercased().hasPrefix($0.lowercased() + ".") }
        }) { return true }
        let arguments = (plist["ProgramArguments"] as? [String] ?? []) + [plist["Program"] as? String].compactMap { $0 }
        let bundle = "/" + ((app.path as NSString).lastPathComponent).lowercased() + "/"
        return arguments.contains { argument in
            let argument = "/" + argument.lowercased() + "/"
            return argument.contains(bundle) || ids.contains { argument.contains("/" + $0.lowercased() + "/") }
        }
    }

    /// Why this leftover must stay as it is, or `nil`. Asked by the scan and again right
    /// before moving it.
    func reason(leftover path: String, isFolder: Bool) -> String? {
        if let reason = Self.reason(path, in: [SafetyFS.join(home + ["Library"])], config.protectedPaths, exclusions) {
            return reason
        }
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == (isFolder ? S_IFDIR : S_IFREG) else {
            return "não é o que a Faxina esperava encontrar ali"
        }
        return nil
    }

    private static func reason(
        _ path: String, in roots: [String], _ protectedPaths: [String], _ exclusions: FileExclusions
    ) -> String? {
        do {
            try PathGuard(
                allowedRoots: roots.map { URL(fileURLWithPath: $0, isDirectory: true) },
                protectedPaths: protectedPaths.map { URL(fileURLWithPath: $0) }
            ).check(URL(fileURLWithPath: path))
        } catch GuardError.protectedPath {
            return "está numa pasta protegida, ou tem uma dentro"
        } catch GuardError.symbolicLink {
            return "o caminho passa por um link"
        } catch GuardError.otherVolume {
            return "fica em outro disco"
        } catch {
            return "não está mais onde deveria"
        }
        let components = SafetyFS.split(path)
        return exclusions.isProtected(downTo: components) || exclusions.hasProtected(inside: components)
            ? "está numa pasta protegida, ou tem uma dentro" : nil
    }

    private func size(_ path: String, _ isFolder: Bool) -> Int64? {
        guard isFolder else {
            var info = stat()
            return lstat(path, &info) == 0 ? Int64(info.st_blocks) * 512 : nil
        }
        guard let size = try? RealSizeMeter().measure(
            URL(fileURLWithPath: path, isDirectory: true), isCancelled: { Task.isCancelled }),
            size.errors == 0, size.otherVolumes == 0
        else { return nil }
        return size.real
    }

    private func path(_ relative: [String]) -> String { SafetyFS.join(home + ["Library"] + relative) }

    private func exists(_ relative: [String]) -> Bool {
        if case .success = SafetyFS.lstat(path(relative)) { true } else { false }
    }

    private func names(_ folder: String) -> [String] {
        guard case .success(let info) = SafetyFS.lstat(folder), info.isDirectory else { return [] }
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted()
    }

    private func isInside(_ path: String, _ app: String) -> Bool {
        let app = SafetyFS.folded(SafetyFS.canonical(SafetyFS.split(app)))
        return SafetyFS.folded(SafetyFS.canonical(SafetyFS.split(path))).starts(with: app)
    }
}

extension AppItem {
    /// The app and everything it certainly left.
    public var total: Int64 { size + leftovers.filter(\.isCertain).reduce(0) { $0 + $1.size } }
}
