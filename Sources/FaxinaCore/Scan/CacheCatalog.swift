import Foundation

/// A cache that the program's own documentation says it creates again. Only these are
/// ever deleted for good.
struct CacheRule: Codable, Sendable, Equatable {
    var id: String
    var name: String
    var kind: CacheItem.Kind
    /// Below `~/Library/Caches`, which no rule can leave.
    var path: String
    /// Every app that writes there: all of them must be closed.
    var bundleIDs: [String]

    var components: [String] { SafetyFS.split(path) }

    var isValid: Bool {
        !id.isEmpty && !name.isEmpty && !bundleIDs.isEmpty && bundleIDs.allSatisfy { !$0.isEmpty }
            && !components.isEmpty && !path.hasPrefix("/") && !path.utf8.contains(0) && !components.contains("..")
    }

    /// The rules shipped with the program. There is no other source.
    static func bundled() throws -> [CacheRule] {
        guard let url = ConfigStore.resource("caches") else { throw ConfigError.fileNotFound("caches.json") }
        return try JSONDecoder().decode([CacheRule].self, from: Data(contentsOf: url))
    }
}

struct InstalledApp: Sendable, Equatable {
    var bundleID: String
    var name: String
    var path: String

    /// Reads the identifier of each app in `folders` and one level below them. Links are
    /// not followed and protected folders are not opened.
    static func all(in folders: [URL], _ exclusions: FileExclusions) -> [InstalledApp] {
        var found: [InstalledApp] = []
        func look(_ components: [String], deeper: Bool) {
            guard !exclusions.isProtected(downTo: components) else { return }
            let names = (try? FileManager.default.contentsOfDirectory(atPath: SafetyFS.join(components))) ?? []
            for name in names.sorted() where !name.hasPrefix(".") {
                let item = components + [name]
                guard case .success(let info) = SafetyFS.lstat(SafetyFS.join(item)), info.isDirectory,
                    !exclusions.isProtected(item, id: info.id)
                else { continue }
                if (name as NSString).pathExtension.lowercased() == "app" {
                    if let app = read(item) { found.append(app) }
                } else if deeper {
                    look(item, deeper: false)
                }
            }
        }
        for folder in folders { look(SafetyFS.canonical(SafetyFS.split(folder.path)), deeper: true) }
        return found
    }

    private static func read(_ components: [String]) -> InstalledApp? {
        let path = SafetyFS.join(components)
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path + "/Contents/Info.plist")),
            let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            let bundleID = info["CFBundleIdentifier"] as? String, !bundleID.isEmpty
        else { return nil }
        return InstalledApp(
            bundleID: bundleID, name: ((components.last ?? "") as NSString).deletingPathExtension, path: path)
    }
}

/// A folder of `~/Library/Caches` that is known to belong to an app.
struct CacheEntry: Sendable, Equatable {
    var ruleID: String
    var name: String
    var kind: CacheItem.Kind
    /// Below `~/Library/Caches`.
    var relative: [String]
    var bundleIDs: [String]
    var action: ActionKind
    var appPath: String?
    /// Of the installed ones, by identifier.
    var appNames: [String: String] = [:]

    /// The rules, then the folders named after the identifier of an installed app, as
    /// Apple tells apps to do. What the app keeps there is not known, so those only go
    /// to the Trash.
    static func all(rules: [CacheRule], apps: [InstalledApp], names: [String], excluding own: String?) -> [CacheEntry] {
        var byID: [String: InstalledApp] = [:]
        for app in apps where byID[app.bundleID.lowercased()] == nil { byID[app.bundleID.lowercased()] = app }

        var entries = rules.filter(\.isValid).map { rule in
            CacheEntry(
                ruleID: "cache-" + rule.id, name: rule.name, kind: rule.kind, relative: rule.components,
                bundleIDs: rule.bundleIDs, action: .delete,
                appPath: rule.bundleIDs.lazy.compactMap { byID[$0.lowercased()]?.path }.first,
                appNames: Dictionary(
                    rule.bundleIDs.compactMap { id in byID[id.lowercased()].map { (id, $0.name) } },
                    uniquingKeysWith: { first, _ in first }))
        }
        let taken = Set(entries.map { SafetyFS.folded($0.relative)[0] })
        for name in names.sorted() {
            let id = name.lowercased()
            // Without a dot it is no identifier, and could be a folder that many share.
            guard id.contains("."), let app = byID[id], !isApple(id), id != own?.lowercased(), !taken.contains(SafetyFS.folded([name])[0])
            else { continue }
            entries.append(
                CacheEntry(
                    ruleID: "cache-app", name: app.name, kind: .app,
                    relative: [name], bundleIDs: [app.bundleID], action: .trash, appPath: app.path,
                    appNames: [app.bundleID: app.name]))
        }
        return entries
    }

    static func isApple(_ bundleID: String) -> Bool {
        let id = bundleID.lowercased()
        return id == "com.apple" || id.hasPrefix("com.apple.")
    }
}
