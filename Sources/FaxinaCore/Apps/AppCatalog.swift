import CoreServices
import Foundation
import Security

/// An installed app and what it says about itself.
public struct AppEntry: Sendable, Equatable, Identifiable {
    /// Why Faxina does not take this one out.
    public enum Block: Sendable, Equatable {
        /// It put something in the system, that only who made it knows how to take out.
        case systemParts
        /// Its identifier could mean other folders.
        case strangeID
    }

    public var path: String
    public var name: String
    public var bundleID: String
    public var version: String?
    /// From Spotlight. `nil` when the system does not know.
    public var lastUsed: Date?
    public var block: Block?
    /// Moving it takes an administrator: the Finder asks for the password, Faxina does not.
    public var needsFinder = false
    /// How Homebrew calls it, when it was Homebrew that installed it.
    public var cask: String?
    /// Its own identifier and the ones of the extensions that come inside it.
    public internal(set) var ids: [String]
    /// Every identifier inside it, also of components that other apps bring along.
    var carried: [String] = []
    /// Other apps that the same Homebrew package installed.
    public internal(set) var caskPeers: [String] = []
    /// Names it goes by.
    var names: [String]
    /// Folders it shares with other apps of the same maker.
    var groups: [String]

    public var id: String { path }
    public var isApple: Bool { CacheEntry.isApple(bundleID) }
}

/// Reads what is installed. Read only.
struct AppCatalog: Sendable {
    let applications: [URL]
    /// `/Library`.
    let systemLibrary: URL
    /// Where Homebrew keeps note of the apps it installed.
    let caskrooms: [URL]
    let exclusions: FileExclusions

    static let standardCaskrooms = ["/opt/homebrew/Caskroom", "/usr/local/Caskroom"]
        .map { URL(fileURLWithPath: $0, isDirectory: true) }

    /// Whether a protected folder keeps apps from being listed.
    var isProtected: Bool {
        applications.contains { exclusions.isProtected(downTo: SafetyFS.canonical(SafetyFS.split($0.path))) }
    }

    /// Every app in the folders, Apple's included: what any of them uses is not a leftover.
    func entries() -> [AppEntry] {
        let casks = casks()
        let system = systemJobs()
        return InstalledApp.all(in: applications, exclusions).map { app in
            entry(app, casks: casks, system: system)
        }
    }

    private func entry(_ app: InstalledApp, casks: [String: Cask], system: SystemParts) -> AppEntry {
        let info = Self.info(app.path)
        let inner = Self.inner(app.path)
        // An extension has to carry the identifier of its app. Anything else inside may be
        // a component that many apps bring along.
        let own = app.bundleID.lowercased() + "."
        let carried = Set(inner.compactMap { Self.info($0)["CFBundleIdentifier"] as? String }).sorted()
        let ids = [app.bundleID] + carried.filter {
            $0.lowercased().hasPrefix(own) && Self.isIdentifier($0)
        }
        var names = [app.name]
        for key in ["CFBundleName", "CFBundleDisplayName"] {
            if let name = info[key] as? String, !names.contains(name) { names.append(name) }
        }
        var block: AppEntry.Block?
        if !Self.isIdentifier(app.bundleID) {
            block = .strangeID
        } else if Self.bringsSystemParts(app.path) || system.belong(to: app.path, ids: ids) {
            block = .systemParts
        }
        let cask = casks[SafetyFS.folded([app.path])[0]]
        return AppEntry(
            path: app.path, name: app.name, bundleID: app.bundleID,
            version: info["CFBundleShortVersionString"] as? String ?? info["CFBundleVersion"] as? String,
            lastUsed: Self.lastUsed(app.path), block: block, needsFinder: !Self.canMove(app.path),
            cask: cask?.name, ids: ids, carried: carried,
            caskPeers: cask.map { mine in casks.values.filter { $0.name == mine.name && $0 != mine }.map(\.app).sorted() } ?? [],
            names: names.filter(Self.isName),
            groups: Set(([app.path] + inner).flatMap(Self.groups)).sorted())
    }

    /// What tells where an app updates itself.
    struct UpdateInfo: Sendable, Equatable {
        var path: String
        var name: String
        var bundleID: String
        var version: String
        /// The number that the feed compares with.
        var build: String
        var isFromAppStore: Bool
        var feed: URL?
        var cask: String?
    }

    func updateInfo() -> [UpdateInfo] {
        let casks = casks()
        return InstalledApp.all(in: applications, exclusions).map { app in
            let info = Self.info(app.path)
            let build = info["CFBundleVersion"] as? String
            let version = info["CFBundleShortVersionString"] as? String
            return UpdateInfo(
                path: app.path, name: app.name, bundleID: app.bundleID, version: version ?? build ?? "",
                build: build ?? version ?? "",
                isFromAppStore: access(app.path + "/Contents/_MASReceipt/receipt", F_OK) == 0,
                feed: (info["SUFeedURL"] as? String).flatMap(URL.init(string:)), cask: casks[SafetyFS.folded([app.path])[0]]?.name)
        }
    }

    // MARK: - Names that may become part of a path

    /// Letters, digits, dots, hyphens and underscores, with at least one dot inside.
    static func isIdentifier(_ text: String) -> Bool {
        guard text.utf8.count < 200, text.utf8.allSatisfy({ byte in
            (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
                || [0x2D, 0x2E, 0x5F].contains(byte)
        }) else { return false }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count > 1 && !parts.contains("")
    }

    static func isName(_ text: String) -> Bool {
        text.count > 2 && text.utf8.count < 200 && !text.hasPrefix(".")
            && !text.unicodeScalars.contains { $0 == "/" || $0 == ":" || $0.value < 0x20 }
            && !text.lowercased().hasPrefix("com.apple.") && !namesOfTheSystem.contains(text.lowercased())
    }

    /// Folders of macOS and of its own apps. An app that goes by one of these names does
    /// not make them its own.
    private static let namesOfTheSystem: Set<String> = [
        "accounts", "addressbook", "animoji", "apple", "app store", "archivedbooks", "automator", "baseband", "books",
        "calendars", "callhistorydb", "callhistorytransactions", "clouddocs", "contacts", "controlcenter", "crashreporter",
        "default", "diagnosticreports", "differentialprivacy", "diskimages", "dock", "facetime", "familycircle", "fileprovider",
        "finder", "homekit", "icdd", "icloud", "identityservices", "itunes", "knowledge", "loc", "mail", "maps", "messages",
        "mobilesync", "music", "networkserviceproxy", "news", "notes", "photos", "podcasts", "preview", "privatecloudcomputed",
        "quick look", "reminders", "safari", "siri", "spotlight", "stickers", "stocks", "syncservices", "system preferences",
        "system settings", "tips", "translation", "trustedpeershelper", "tv", "videosubscriptionsd", "voicetrigger", "weather",
    ]

    // MARK: - Inside the app

    private static func info(_ bundle: String) -> [String: Any] {
        for place in ["/Contents/Info.plist", "/Info.plist"] {
            if let data = FileManager.default.contents(atPath: bundle + place),
                let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
                return info
            }
        }
        return [:]
    }

    /// Extensions and helper apps, in the places where they go.
    private static func inner(_ app: String) -> [String] {
        ["PlugIns", "Extensions", "XPCServices", "Helpers", "Frameworks", "Library/LoginItems", "Resources", "MacOS", "SharedSupport"].flatMap { place in
            let folder = app + "/Contents/" + place
            return names(folder).filter { ["appex", "app", "xpc"].contains(($0 as NSString).pathExtension.lowercased()) }
                .map { folder + "/" + $0 }
        }
    }

    private static func names(_ folder: String) -> [String] {
        guard case .success(let info) = SafetyFS.lstat(folder), info.isDirectory else { return [] }
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted()
    }

    /// System extensions, and services that run as the administrator.
    private static func bringsSystemParts(_ app: String) -> Bool {
        ["SystemExtensions", "LaunchDaemons", "LaunchServices"].contains { !names(app + "/Contents/Library/" + $0).isEmpty }
    }

    /// The folders in `Group Containers` that it was signed to use.
    private static func groups(_ bundle: String) -> [String] {
        var code: SecStaticCode?
        var info: CFDictionary?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: bundle) as CFURL, [], &code) == errSecSuccess, let code,
            SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
            let rights = (info as? [String: Any])?[kSecCodeInfoEntitlementsDict as String] as? [String: Any],
            let groups = rights["com.apple.security.application-groups"] as? [String]
        else { return [] }
        return groups.filter { isIdentifier($0) && !$0.lowercased().contains("com.apple.") }
    }

    private static func lastUsed(_ path: String) -> Date? {
        MDItemCreate(nil, path as CFString).flatMap { MDItemCopyAttribute($0, kMDItemLastUsedDate) as? Date }
    }

    /// Taking a folder to another place writes in the folder itself, not only in the one
    /// that holds it. Two questions: asked together, macOS ignores the first.
    static func canMove(_ path: String) -> Bool { access(path, W_OK) == 0 && access(path, _DELETE_OK) == 0 }

    // MARK: - Around the app

    struct SystemParts {
        var jobs: [LaunchControl.Job]
        /// Names of files and labels, whether the file could be understood or not.
        var names: [String]

        func belong(to app: String, ids: [String]) -> Bool {
            jobs.contains { $0.isInside(app) }
                || names.contains { tool in
                    ids.contains { tool.lowercased() == $0.lowercased() || tool.lowercased().hasPrefix($0.lowercased() + ".") }
                }
        }
    }

    private func systemJobs() -> SystemParts {
        let base = systemLibrary.path
        var parts = SystemParts(jobs: [], names: Self.names(base + "/PrivilegedHelperTools"))
        for place in ["LaunchDaemons", "LaunchAgents"] {
            for name in Self.names(base + "/" + place) {
                parts.names.append((name as NSString).deletingPathExtension)
                guard let job = LaunchControl.Job(contentsOf: base + "/" + place + "/" + name) else { continue }
                parts.jobs.append(job)
                parts.names.append(job.label)
            }
        }
        return parts
    }

    struct Cask: Equatable {
        var name: String
        var app: String
    }

    /// By the path of the app: Homebrew leaves a link to it, in `<name>/<version>`.
    private func casks() -> [String: Cask] {
        var found: [String: Cask] = [:]
        for room in caskrooms {
            for cask in Self.names(room.path) where Self.isCask(cask) {
                for version in Self.names(room.path + "/" + cask) where !version.hasPrefix(".") {
                    let folder = room.path + "/" + cask + "/" + version
                    for name in Self.names(folder) where name.hasSuffix(".app") {
                        guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: folder + "/" + name)
                        else { continue }
                        found[SafetyFS.folded([target])[0]] = Cask(name: cask, app: target)
                    }
                }
            }
        }
        return found
    }

    /// It is shown as part of a command to copy.
    static func isCask(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix("-") && !name.hasPrefix(".")
            && name.utf8.allSatisfy { byte in
                (0x30...0x39).contains(byte) || (0x61...0x7A).contains(byte) || [0x2B, 0x2D, 0x2E, 0x40, 0x5F].contains(byte)
            }
    }
}
