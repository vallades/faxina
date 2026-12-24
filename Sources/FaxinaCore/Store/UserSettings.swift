import Foundation

/// The part of the configuration that a settings screen edits. Paths are absolute.
public struct UserSettings: Equatable, Sendable {
    public var roots: [String]
    public var protectedPaths: [String]
    public var idleDays: Int
    public var fileRoots: [String]

    public init(roots: [String], protectedPaths: [String], idleDays: Int, fileRoots: [String] = []) {
        self.fileRoots = fileRoots
        self.roots = roots
        self.protectedPaths = protectedPaths
        self.idleDays = idleDays
    }
}

extension ConfigStore {
    /// What is in effect now: the user's file, or the bundled defaults.
    public static func userSettings() throws -> UserSettings {
        try userSettings(at: userURL)
    }

    /// Writes `settings` to the user's file, keeping every other key.
    ///
    /// `previous` is what was on screen when the edit began. If the file says
    /// something else by now, nothing is written: saving a stale list could drop a
    /// folder protected in the meantime. A file that cannot be read is never
    /// replaced, for the same reason. The file it replaces is kept beside it, as
    /// `config.json.bak`.
    public static func saveUserSettings(_ settings: UserSettings, replacing previous: UserSettings) throws {
        try saveUserSettings(settings, replacing: previous, at: userURL)
    }

    static func userSettings(at url: URL) throws -> UserSettings {
        let config = try load(from: nil, userURL: url)
        return UserSettings(
            roots: config.roots, protectedPaths: config.protectedPaths, idleDays: config.idleDays,
            fileRoots: config.fileRoots ?? [])
    }

    static func saveUserSettings(_ settings: UserSettings, replacing previous: UserSettings, at url: URL) throws {
        func refuse(_ detail: String) -> ConfigError { .unreadable(path: url.path, detail: detail) }

        let manager = FileManager.default
        let folder = url.deletingLastPathComponent()
        if isSymbolicLink(folder.path) { throw refuse("a pasta é um link simbólico") }

        // `attributesOfItem` does not follow links.
        let attributes = try? manager.attributesOfItem(atPath: url.path)
        if let attributes {
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                attributes[.referenceCount] as? Int == 1
            else {
                throw refuse("não é um arquivo comum (link simbólico ou hard link); edite-o à mão")
            }
        }

        // Throws for a broken file, before anything is written.
        guard try userSettings(at: url) == previous else {
            throw refuse("o arquivo mudou enquanto era editado; recarregue e tente de novo")
        }

        try check(settings)

        guard let source = attributes == nil ? bundledURL : url else {
            throw ConfigError.fileNotFound("default.json")
        }
        do {
            let original = try Data(contentsOf: source)
            guard var document = try JSONSerialization.jsonObject(with: original) as? [String: Any] else {
                throw refuse("o conteúdo não é uma configuração válida")
            }
            // Only what changed is rewritten, and surviving paths keep the spelling
            // they have: `~/x` still means something in a copy on another Mac.
            let base = source.absoluteURL.deletingLastPathComponent()
            func respelled(_ paths: [String], key: String) throws -> [String] {
                var written: [String: String] = [:]
                for original in document[key] as? [String] ?? [] {
                    written[try absolutePath(original, relativeTo: base)] = original
                }
                return paths.map { written[$0] ?? $0 }
            }
            if settings.roots != previous.roots {
                document["roots"] = try respelled(settings.roots, key: "roots")
            }
            if settings.protectedPaths != previous.protectedPaths {
                document["protectedPaths"] = try respelled(settings.protectedPaths, key: "protectedPaths")
            }
            if settings.fileRoots != previous.fileRoots {
                document["fileRoots"] = try respelled(settings.fileRoots, key: "fileRoots")
            }
            if settings.idleDays != previous.idleDays {
                document["idleDays"] = settings.idleDays
            }
            let updated = try JSONSerialization.data(
                withJSONObject: document, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])

            try manager.createDirectory(
                at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if attributes != nil {
                try writePrivately(original, to: url.appendingPathExtension("bak"))
            }
            try writePrivately(updated, to: url)
        } catch let error as ConfigError {
            throw error
        } catch {
            throw refuse(SystemMessage.describe(error))
        }
    }

    private static func check(_ settings: UserSettings) throws {
        guard settings.idleDays >= 0 else {
            throw ConfigError.invalidValue("\"idleDays\" não pode ser negativo (\(settings.idleDays))")
        }
        for path in settings.roots + settings.protectedPaths {
            guard path.hasPrefix("/") else {
                throw ConfigError.invalidValue("o caminho precisa ser absoluto: \(path)")
            }
        }
        try validateFileRoots(settings.fileRoots)

        // With no root yet there is nothing that could be scanned or removed.
        guard !settings.roots.isEmpty else { return }
        try validate(
            Config(
                roots: settings.roots, protectedPaths: settings.protectedPaths,
                idleDays: settings.idleDays, rules: []))
    }

    /// Atomic: the file is either the old one or the whole new one.
    private static func writePrivately(_ data: Data, to url: URL) throws {
        // An atomic write replaces whatever has the name, a link included.
        if isSymbolicLink(url.path) {
            throw ConfigError.unreadable(path: url.path, detail: "é um link simbólico")
        }
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private static func isSymbolicLink(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFLNK
    }
}
