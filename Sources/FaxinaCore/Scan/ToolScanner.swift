import Foundation

public enum Tool: String, Sendable, CaseIterable {
    case homebrew, npm, pnpm, uv, gitLFS = "git-lfs"

    var programName: String {
        switch self {
        case .homebrew: "brew"
        case .npm: "npm"
        case .pnpm: "pnpm"
        case .uv: "uv"
        case .gitLFS: "git-lfs"
        }
    }

    /// What cleans. Fixed here: neither the configuration nor the screen changes it.
    var arguments: [String] {
        switch self {
        case .homebrew: ["cleanup"]
        // `--force` is how npm asks for a confirmation, which Faxina has by then.
        case .npm: ["cache", "clean", "--force"]
        case .pnpm: ["store", "prune"]
        case .uv: ["cache", "prune"]
        // Asks the server for every file first, and stops if it lacks one of them.
        case .gitLFS: ["prune", "--verify-remote", "--verify-unreachable", "--when-unverified=halt"]
        }
    }

    var environment: [String: String] {
        switch self {
        case .homebrew:
            // Otherwise it would also uninstall programs that nothing else needs.
            [
                "HOMEBREW_NO_AUTOREMOVE": "1", "HOMEBREW_NO_AUTO_UPDATE": "1", "HOMEBREW_NO_ANALYTICS": "1",
                "HOMEBREW_NO_ENV_HINTS": "1", "HOMEBREW_NO_COLOR": "1", "HOMEBREW_NO_EMOJI": "1",
            ]
        // It deletes old logs whenever it runs, so it is sent to a folder that has none.
        case .npm:
            [
                "NPM_CONFIG_LOGS_MAX": "0", "NPM_CONFIG_LOGS_DIR": Self.nowhere, "NPM_CONFIG_UPDATE_NOTIFIER": "false",
            ]
        // Its command also empties another folder, that is not the one shown.
        case .pnpm:
            [
                "NPM_CONFIG_CACHE_DIR": Self.nowhere, "npm_config_cache_dir": Self.nowhere,
                "PNPM_CONFIG_CACHE_DIR": Self.nowhere, "pnpm_config_cache_dir": Self.nowhere,
                "NPM_CONFIG_UPDATE_NOTIFIER": "false",
            ]
        case .uv: ["UV_OFFLINE": "1", "UV_NO_PROGRESS": "1"]
        case .gitLFS: LFSRepository.environment
        }
    }

    /// Comes with macOS: always empty, and only the system may write there.
    private static let nowhere = "/var/empty"
}

/// One command that may be run, and what it is about.
public struct ToolItem: Sendable, Equatable, Identifiable {
    public var tool: Tool
    /// Absolute path.
    public var program: String
    public var arguments: [String]
    /// Where it runs: the home folder or, for Git LFS, the repository.
    public var directory: String
    /// The folder it cleans.
    public var folder: String
    public var folderSize: Int64
    /// What it would free, when there is a way to know. `nil` for the ones that only say
    /// so after cleaning.
    public var size: Int64?
    /// What the simulation listed, when the tool has one: paths, or files of Git LFS.
    public var removals: [String]
    /// The server that will be asked, for Git LFS.
    public var server: String?
    var identity: FileIdentity

    public var id: String { tool.rawValue + ":" + folder }
    public var command: String { ([program] + arguments).joined(separator: " ") }
    /// Old versions of installed programs, that Homebrew removes along with its cache.
    public var oldVersions: [String] {
        tool == .homebrew ? removals.filter { $0.contains("/Cellar/") || $0.contains("/Caskroom/") } : []
    }
}

public struct ToolScanResult: Sendable, Equatable {
    public var items: [ToolItem]
    public var skipped: [Skipped]

    public init(items: [ToolItem] = [], skipped: [Skipped] = []) {
        self.items = items
        self.skipped = skipped
    }
}

/// Looks for the caches of developer tools and for old Git LFS files, asking each tool.
/// It only runs questions and simulations. Nothing here uses the network.
public struct ToolScanner: Sendable {
    let runner: ToolRunner
    private let config: Config
    private let home: [String]
    private let exclusions: FileExclusions
    private let minimumSize: Int64

    public init(config: Config, home: URL, programFolders: [String]? = nil) {
        self.init(
            config: config, home: home,
            runner: ToolRunner(home: home, folders: programFolders ?? ToolRunner.standardFolders(home: home)))
    }

    init(config: Config, home: URL, runner: ToolRunner, minimumSize: Int64 = 1_000_000) {
        self.config = config
        self.home = SafetyFS.canonical(SafetyFS.split(home.path))
        self.runner = runner
        self.minimumSize = minimumSize
        exclusions = FileExclusions(protectedPaths: config.protectedPaths, home: home)
    }

    /// Throws `CancellationError` when the task is cancelled.
    public func scan(progress: (@Sendable (String) -> Void)? = nil) throws -> ToolScanResult {
        var result = ToolScanResult()
        for tool in Tool.allCases {
            try Task.checkCancellation()
            progress?(tool.programName)
            let program: String
            do {
                guard let found = try runner.program(tool.programName) else { continue }
                program = found
            } catch {
                result.skipped.append(Skipped(path: tool.programName, reason: Self.describe(error)))
                continue
            }
            let folders = tool == .gitLFS ? try repositories(progress) : [SafetyFS.join(home)]
            for folder in folders {
                try Task.checkCancellation()
                if tool == .gitLFS { progress?(folder) }
                do {
                    if let item = try inspect(tool, program, folder) { result.items.append(item) }
                } catch {
                    result.skipped.append(
                        Skipped(path: tool == .gitLFS ? folder : program, reason: Self.describe(error)))
                }
            }
        }
        return result
    }

    /// The same command as it would be proposed now. Throws a reason when it would not.
    func refresh(_ item: ToolItem) throws -> ToolItem {
        guard let program = try runner.program(item.tool.programName) else {
            throw ToolError("o \(item.tool.programName) não foi encontrado")
        }
        guard let now = try inspect(item.tool, program, item.directory) else {
            throw ToolError("não há mais nada para limpar aqui")
        }
        return now
    }

    /// `nil` when there is nothing worth cleaning.
    private func inspect(_ tool: Tool, _ program: String, _ directory: String) throws -> ToolItem? {
        switch tool {
        case .homebrew: try homebrew(program)
        case .npm:
            try cache(tool, program, usual: [".npm"], question: ["config", "get", "cache"], inner: "_cacache", exact: true)
        case .pnpm: try cache(tool, program, usual: ["Library", "pnpm"], question: ["store", "path"])
        case .uv: try cache(tool, program, usual: [".cache", "uv"], question: ["cache", "dir"])
        case .gitLFS:
            try repository(program, directory)
        }
    }

    private func repository(_ program: String, _ directory: String) throws -> ToolItem? {
        try refuseProtected(directory, "pasta protegida")
        return try LFSRepository(path: directory, program: program, runner: runner).item(check: check)
    }

    /// Protected, inside something protected or with something protected in it.
    private func refuseProtected(_ folder: String, _ message: String) throws {
        let parts = SafetyFS.split(folder)
        if exclusions.isProtected(downTo: parts) || exclusions.hasProtected(inside: parts) { throw ToolError(message) }
    }

    // MARK: - Caches in one folder

    /// - Parameter usual: npm and pnpm create their folder when asked about it, so they
    ///   are only asked when it is already there.
    private func cache(
        _ tool: Tool, _ program: String, usual: [String], question: [String], inner: String? = nil, exact: Bool = false
    ) throws -> ToolItem? {
        guard case .success = SafetyFS.lstat(SafetyFS.join(home + usual)) else { return nil }
        let directory = SafetyFS.join(home)
        let answer = try runner.run(program, question, in: directory, limit: .question, extra: tool.environment)
        let lines = String(decoding: answer.stdout, as: UTF8.self).split(separator: "\n")
        guard answer.status == 0, lines.count == 1, lines[0].hasPrefix("/") else {
            throw ToolError("o \(tool.programName) não disse onde guarda o cache")
        }
        let folder = SafetyFS.join(SafetyFS.split(String(lines[0])) + (inner.map { [$0] } ?? []))
        guard case .success = SafetyFS.lstat(folder) else { return nil }
        try check(folder)
        let size = try measure(folder)
        guard size >= minimumSize else { return nil }
        return ToolItem(
            tool: tool, program: program, arguments: tool.arguments, directory: directory, folder: folder,
            folderSize: size, size: exact ? size : nil, removals: [], identity: try Self.identity(folder))
    }

    /// Below the home folder (or a folder of projects), with no link on the way, and with
    /// nothing protected in it.
    private func check(_ folder: String) throws {
        let roots = [SafetyFS.join(home)] + config.roots
        do {
            try PathGuard(
                allowedRoots: roots.map { URL(fileURLWithPath: $0, isDirectory: true) },
                protectedPaths: config.protectedPaths.map { URL(fileURLWithPath: $0) }
            ).check(URL(fileURLWithPath: folder, isDirectory: true))
        } catch GuardError.protectedPath {
            throw ToolError("pasta protegida")
        } catch GuardError.symbolicLink {
            throw ToolError("o caminho passa por um link")
        } catch GuardError.otherVolume {
            throw ToolError("fica em outro disco")
        } catch {
            throw ToolError("fica fora da sua pasta pessoal e das pastas de projetos")
        }
        guard case .success(let info) = SafetyFS.lstat(folder), info.isDirectory else {
            throw ToolError("não é uma pasta")
        }
    }

    // MARK: - Homebrew

    private func homebrew(_ program: String) throws -> ToolItem? {
        let directory = SafetyFS.join(home)
        let tool = Tool.homebrew
        func ask(_ question: String) throws -> String {
            let answer = try runner.run(program, [question], in: directory, limit: .question, extra: tool.environment)
            return answer.status == 0
                ? String(decoding: answer.stdout, as: UTF8.self).trimmingCharacters(in: .newlines) : ""
        }
        let prefix = try ask("--prefix")
        guard prefix.hasPrefix("/"), program.hasPrefix(prefix + "/") else {
            throw ToolError("o Homebrew não disse onde está instalado")
        }
        let cache = directory + "/Library/Caches/Homebrew"
        guard SafetyFS.canonical(SafetyFS.split(try ask("--cache"))) == SafetyFS.canonical(SafetyFS.split(cache)) else {
            throw ToolError("o Homebrew guarda os downloads em outra pasta")
        }
        // It also removes small files that the simulation does not mention, anywhere here.
        let places = [prefix, cache, directory + "/Library/Logs/Homebrew"]
        for place in places { try refuseProtected(place, "o Homebrew limparia uma pasta protegida") }
        if case .success = SafetyFS.lstat(cache) { try check(cache) }
        let simulated = try runner.run(
            program, tool.arguments + ["--dry-run"], in: directory, limit: .simulation, extra: tool.environment)
        guard simulated.status == 0 else {
            throw ToolError("a simulação do Homebrew falhou (código \(simulated.status))")
        }
        var lines = try Self.removals(String(decoding: simulated.stdout, as: UTF8.self), prefix: prefix)
        for line in lines {
            let parts = SafetyFS.split(line.path)
            guard !parts.contains(".."), places.contains(where: { line.path.hasPrefix($0 + "/") }) else {
                throw ToolError("o Homebrew quer limpar fora das pastas dele: \(line.path)")
            }
        }
        lines += try Self.unreferencedDownloads(cache, without: Set(lines.map(\.path))).map { ($0, true) }
        let meter = RealSizeMeter()
        let size = lines.reduce(Int64(0)) { sum, line in
            guard line.whole else { return sum }
            return sum + ((try? meter.measure(URL(fileURLWithPath: line.path)))?.real ?? 0)
        }
        guard size >= minimumSize else { return nil }
        return ToolItem(
            tool: tool, program: program, arguments: tool.arguments, directory: directory, folder: prefix,
            folderSize: size, size: size, removals: lines.map(\.path).sorted(), identity: try Self.identity(prefix))
    }

    /// Files in `downloads` that no link of the cache leads to, once `removed` is gone.
    /// Homebrew deletes them all, and its simulation does not say so.
    private static func unreferencedDownloads(_ cache: String, without removed: Set<String>) throws -> [String] {
        let folder = cache + "/downloads"
        guard case .success = SafetyFS.lstat(folder) else { return [] }
        guard case .success(let downloads) = FileSystem.list(folder) else {
            throw ToolError("não foi possível ler os downloads do Homebrew")
        }
        var inUse = Set<String>()
        for place in ["", "/Cask", "/api/cask", "/api/formula", "/gh-actions-artifact"] {
            guard case .success(let listing) = FileSystem.list(cache + place) else { continue }
            for entry in listing.entries where entry.kind == .symbolicLink {
                let link = cache + place + "/" + entry.name
                if !removed.contains(link), let target = SafetyFS.realPath(link) { inUse.insert(target) }
            }
        }
        return downloads.entries.map { folder + "/" + $0.name }
            .filter { !removed.contains($0) && !inUse.contains(SafetyFS.realPath($0) ?? $0) }
    }

    /// Reads `brew cleanup --dry-run`. Anything it would do that is not understood throws.
    /// `whole` is false when only part of the folder goes.
    static func removals(_ output: String, prefix: String) throws -> [(path: String, whole: Bool)] {
        var found: [(path: String, whole: Bool)] = []
        for line in output.split(separator: "\n").map(String.init) {
            guard line.contains("Would ") else { continue }
            var path: String?
            var whole = true
            if line.hasPrefix("Would remove: "), let end = line.range(of: " (", options: .backwards) {
                path = String(line[line.index(line.startIndex, offsetBy: 14)..<end.lowerBound])
            } else if let prefix = ["Would remove (broken link): ", "Would remove (empty directory): "]
                .first(where: line.hasPrefix) {
                path = String(line.dropFirst(prefix.count))
            } else if line.hasPrefix("Would prune "), let start = line.range(of: " from: ") {
                path = String(line[start.upperBound...])
                whole = false
            } else if line.hasPrefix("Would remove Library/Homebrew/vendor/bundle/ruby/") {
                // What an older Ruby of Homebrew left, as Git lists it. Homebrew itself is
                // in the prefix or, on Intel, in a folder of it.
                let relative = "/" + line.dropFirst(13)
                path = [prefix, prefix + "/Homebrew"].map { $0 + relative }
                    .first { if case .success = SafetyFS.lstat($0) { true } else { false } }
            }
            guard let path, path.hasPrefix("/") else {
                throw ToolError("o Homebrew faria algo que a Faxina não reconhece: \(line)")
            }
            found.append((path, whole))
        }
        return found
    }

    // MARK: - Repositories with Git LFS

    /// Below the folders of projects. Links, hidden folders, dependencies and what is
    /// protected are not entered. Worktrees and submodules have a `.git` file, not a
    /// folder, and are left out: a worktree shares the files of its repository.
    private func repositories(_ progress: (@Sendable (String) -> Void)?) throws -> [String] {
        var found: [String] = []
        var seen = Set<SafetyFS.ID>()
        var pending = config.roots.map { SafetyFS.canonical(SafetyFS.split($0)) }
        while let folder = pending.popLast() {
            try Task.checkCancellation()
            let path = SafetyFS.join(folder)
            guard case .success(let info) = SafetyFS.lstat(path), info.isDirectory, seen.insert(info.id).inserted,
                !exclusions.isProtected(downTo: folder), case .success(let listing) = FileSystem.list(path)
            else { continue }
            for entry in listing.entries where entry.kind == .directory {
                if entry.name == ".git" {
                    if case .success = SafetyFS.lstat(path + "/.git/lfs/objects") { found.append(path) }
                } else if !entry.name.hasPrefix("."), !FileExclusions.dependencyFolders.contains(entry.name),
                    folder != home || entry.name != "Library" {
                    pending.append(folder + [entry.name])
                }
            }
        }
        return found.sorted()
    }

    // MARK: - Shared

    static func identity(_ folder: String) throws -> FileIdentity {
        do {
            return try PathGuard.identity(of: URL(fileURLWithPath: folder, isDirectory: true))
        } catch {
            throw ToolError("não foi possível ler a pasta")
        }
    }

    private func measure(_ folder: String) throws -> Int64 {
        let size = try RealSizeMeter().measure(
            URL(fileURLWithPath: folder, isDirectory: true), isCancelled: { Task.isCancelled })
        try Task.checkCancellation()
        return size.real
    }

    static func describe(_ error: any Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? SystemMessage.describe(error)
    }
}
