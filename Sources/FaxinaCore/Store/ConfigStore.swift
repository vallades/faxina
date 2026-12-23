import Foundation

public enum ConfigError: Error, Equatable, Sendable, LocalizedError {
    case fileNotFound(String)
    case unreadable(path: String, detail: String)
    case invalidJSON(path: String, detail: String)
    case invalidValue(String)
    case dangerousRoot(String)

    public var errorDescription: String? {
        switch self {
        case .fileNotFound(let path):
            return "Arquivo de configuração não encontrado: \(path)"
        case .unreadable(let path, let detail):
            return "Não foi possível ler a configuração \(path): \(detail)"
        case .invalidJSON(let path, let detail):
            return "Configuração inválida em \(path): \(detail)"
        case .invalidValue(let detail):
            return "Valor inválido na configuração: \(detail)"
        case .dangerousRoot(let path):
            return "Raiz não permitida: \(path). Não use /, a sua pasta pessoal nem uma pasta que a contenha; "
                + "escolha uma pasta de projetos."
        }
    }
}

public enum ConfigStore {
    /// `~/.faxina/config.json`
    public static var userURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".faxina/config.json")
    }

    /// The defaults shipped with the program.
    public static var bundledURL: URL? {
        Bundle.module.url(forResource: "default", withExtension: "json")
    }

    /// Loads `url`, else `userURL` if present, else the bundled defaults.
    /// Returned `roots` and `protectedPaths` are absolute.
    ///
    /// `~` is expanded; relative paths are resolved against the folder of the file that declares them.
    public static func load(from url: URL? = nil) throws -> Config {
        try load(from: url, userURL: userURL)
    }

    /// The file `load(from:)` reads.
    public static func effectiveURL(from url: URL? = nil) throws -> URL {
        try effectiveURL(from: url, userURL: userURL)
    }

    static func effectiveURL(from url: URL?, userURL: URL) throws -> URL {
        if let url { return url }
        // `attributesOfItem` does not follow links: a broken link must fail loudly,
        // not silently fall back to the defaults (and lose `protectedPaths`).
        if (try? FileManager.default.attributesOfItem(atPath: userURL.path)) != nil { return userURL }
        guard let bundled = bundledURL else { throw ConfigError.fileNotFound("default.json") }
        return bundled
    }

    static func load(from url: URL?, userURL: URL) throws -> Config {
        let source = try effectiveURL(from: url, userURL: userURL)
        let data: Data
        do {
            data = try Data(contentsOf: source)
        } catch CocoaError.fileReadNoSuchFile {
            throw ConfigError.fileNotFound(source.path)
        } catch {
            throw ConfigError.unreadable(path: source.path, detail: SystemMessage.describe(error))
        }

        // Before decoding: a misspelled key explains better than "missing key", and
        // a misspelled optional one (`lockfiles`) would otherwise change behavior
        // without a word.
        try rejectUnknownKeys(data, path: source.path)

        var config: Config
        do {
            config = try JSONDecoder().decode(Config.self, from: data)
        } catch let error as DecodingError {
            throw ConfigError.invalidJSON(path: source.path, detail: describe(error))
        }

        try validateValues(config)
        let base = source.absoluteURL.deletingLastPathComponent()
        config.roots = try config.roots.map { try absolutePath($0, relativeTo: base) }
        config.protectedPaths = try config.protectedPaths.map { try absolutePath($0, relativeTo: base) }
        return config
    }

    /// Configuration for actions on disk. With an explicit file, what the user's
    /// own configuration protects stays protected.
    public static func loadForApply(from url: URL? = nil) throws -> Config {
        try loadForApply(from: url, userURL: userURL)
    }

    static func loadForApply(from url: URL?, userURL: URL) throws -> Config {
        var config = try load(from: url, userURL: userURL)
        if url != nil {
            // A broken user file fails here instead of silently protecting nothing.
            config.protectedPaths += try load(from: nil, userURL: userURL).protectedPaths
        }
        return config
    }

    /// Creates the user's configuration: the defaults with `root` as the folder to
    /// scan. Never replaces an existing file.
    @discardableResult
    public static func createUserConfig(root: String) throws -> URL {
        try createUserConfig(root: root, at: userURL)
    }

    @discardableResult
    static func createUserConfig(root: String, at url: URL) throws -> URL {
        guard let bundled = bundledURL else { throw ConfigError.fileNotFound("default.json") }
        var config = try load(from: bundled, userURL: url)
        config.roots = [root]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            try encoder.encode(config).write(to: url, options: .withoutOverwriting)
        } catch {
            throw ConfigError.unreadable(path: url.path, detail: SystemMessage.describe(error))
        }
        return url
    }

    /// Expands `~` and returns a standardized absolute path.
    public static func absolutePath(_ path: String, relativeTo base: URL? = nil) throws -> String {
        // An empty path would silently resolve to the base folder.
        guard !path.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw ConfigError.invalidValue("há um caminho vazio")
        }
        let expanded = (path as NSString).expandingTildeInPath
        let url: URL
        if expanded.hasPrefix("/") {
            url = URL(fileURLWithPath: expanded)
        } else {
            let base = base ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            url = base.appendingPathComponent(expanded)
        }
        return url.standardizedFileURL.path
    }

    /// Checks to run before scanning, after command line overrides.
    public static func validate(
        _ config: Config,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws {
        try validateValues(config)
        guard !config.roots.isEmpty else { throw ConfigError.invalidValue("nenhuma raiz em \"roots\". Use --root <pasta>.") }

        // Compared by device and inode, so case, symlinks and firmlinks do not fool it.
        var forbidden: [URL] = []
        var current = home.standardizedFileURL
        while current.path != "/" {
            forbidden.append(current)
            forbidden.append(URL(fileURLWithPath: "/System/Volumes/Data" + current.path))
            current = current.deletingLastPathComponent()
        }
        forbidden.append(URL(fileURLWithPath: "/"))
        forbidden.append(URL(fileURLWithPath: "/System/Volumes/Data"))
        let forbiddenKeys = Set(forbidden.compactMap(fileKey))
        let forbiddenPaths = Set(forbidden.map(\.path))

        for root in config.roots {
            let url = URL(fileURLWithPath: root).standardizedFileURL
            if forbiddenPaths.contains(url.path) || fileKey(url).map(forbiddenKeys.contains) == true {
                throw ConfigError.dangerousRoot(root)
            }
        }
    }

    private static func fileKey(_ url: URL) -> String? {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        return "\(info.st_dev):\(info.st_ino)"
    }

    private static func validateValues(_ config: Config) throws {
        guard config.idleDays >= 0 else {
            throw ConfigError.invalidValue("\"idleDays\" não pode ser negativo (\(config.idleDays))")
        }
        for rule in config.rules {
            let name = rule.match.dirName
            if name.isEmpty || name == "." || name == ".." || name.contains("/") {
                throw ConfigError.invalidValue(
                    "regra \"\(rule.id)\": \"dirName\" deve ser o nome de uma única pasta, não \"\(name)\"")
            }
        }
    }

    private static func rejectUnknownKeys(_ data: Data, path: String) throws {
        // Malformed JSON and wrong types are reported by the decoder.
        guard let top = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }

        func check(_ object: Any?, _ allowed: [String], at location: String) throws {
            guard let object = object as? [String: Any] else { return }
            guard let key = object.keys.sorted().first(where: { !allowed.contains($0) }) else { return }
            throw ConfigError.invalidJSON(
                path: path,
                detail: "chave desconhecida \"\(key)\" \(location). Chaves aceitas ali: "
                    + allowed.joined(separator: ", "))
        }

        try check(top, ["roots", "protectedPaths", "idleDays", "rules"], at: "na raiz do documento")
        for (index, rule) in ((top["rules"] as? [Any]) ?? []).enumerated() {
            let location = "rules[\(index)]"
            try check(rule, ["id", "match", "require", "action", "regenerate"], at: "em \(location)")
            let fields = rule as? [String: Any]
            try check(fields?["match"], ["dirName"], at: "em \(location).match")
            try check(fields?["require"], ["siblings", "lockfiles", "gitIgnored"], at: "em \(location).require")
        }
    }

    /// Only the position is taken from Foundation's English description.
    private static func position(in detail: String) -> String {
        guard let found = detail.firstMatch(of: /line (\d+), column (\d+)/) else { return "" }
        return " (linha \(found.output.1), coluna \(found.output.2))"
    }

    private static func describe(_ error: DecodingError) -> String {
        func location(_ path: [any CodingKey]) -> String {
            let text = path.reduce(into: "") { result, key in
                if let index = key.intValue {
                    result += "[\(index)]"
                } else {
                    result += result.isEmpty ? key.stringValue : ".\(key.stringValue)"
                }
            }
            return text.isEmpty ? "na raiz do documento" : "em \(text)"
        }
        switch error {
        case .keyNotFound(let key, let context):
            return "falta a chave \"\(key.stringValue)\" \(location(context.codingPath))"
        case .typeMismatch(_, let context):
            return "tipo errado \(location(context.codingPath))"
        case .valueNotFound(_, let context):
            return "valor nulo ou ausente \(location(context.codingPath))"
        case .dataCorrupted(let context):
            if context.codingPath.isEmpty {
                let detail = (context.underlyingError as NSError?)?.userInfo[NSDebugDescriptionErrorKey] as? String
                return "JSON mal formado" + position(in: detail ?? "")
            }
            return "valor não aceito \(location(context.codingPath))"
        @unknown default:
            return "o conteúdo não é uma configuração válida"
        }
    }
}
