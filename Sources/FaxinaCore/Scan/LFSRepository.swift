import Foundation

/// The old Git LFS files of one repository.
///
/// A repository may come from anywhere, and its configuration can name programs that Git
/// runs. Only the ones whose whole configuration is known to be harmless are used.
struct LFSRepository {
    let path: String
    let program: String
    let runner: ToolRunner

    static let git = "/usr/bin/git"

    static let environment = [
        "LC_ALL": "C",
        "GIT_TERMINAL_PROMPT": "0", "GCM_INTERACTIVE": "never", "SSH_ASKPASS_REQUIRE": "never",
        "GIT_NO_LAZY_FETCH": "1", "GIT_OPTIONAL_LOCKS": "0", "GIT_ALLOW_PROTOCOL": "file:git:http:https:ssh",
        // Away from a terminal, the simulation would name only one of the files.
        "GIT_LFS_FORCE_PROGRESS": "1",
        // These win over the repository's own, for every Git that runs below this one.
        "GIT_CONFIG_COUNT": "7",
        "GIT_CONFIG_KEY_0": "core.hooksPath", "GIT_CONFIG_VALUE_0": "/dev/null",
        "GIT_CONFIG_KEY_1": "core.fsmonitor", "GIT_CONFIG_VALUE_1": "false",
        // Always asks the server through the documented interface, that says what it lacks.
        "GIT_CONFIG_KEY_2": "lfs.sshtransfer", "GIT_CONFIG_VALUE_2": "never",
        // Git runs this filter on changed files, even in a simulation. It would store new
        // files, or run whatever the repository put in its place.
        "GIT_CONFIG_KEY_3": "filter.lfs.process", "GIT_CONFIG_VALUE_3": "",
        "GIT_CONFIG_KEY_4": "filter.lfs.clean", "GIT_CONFIG_VALUE_4": "",
        "GIT_CONFIG_KEY_5": "filter.lfs.smudge", "GIT_CONFIG_VALUE_5": "",
        "GIT_CONFIG_KEY_6": "filter.lfs.required", "GIT_CONFIG_VALUE_6": "false",
    ]

    /// `nil` when there is nothing old in it. Simulates only, without the network.
    func item(check: (String) throws -> Void) throws -> ToolItem? {
        let storage = path + "/.git/lfs"
        let objects = storage + "/objects"
        try check(path + "/.git")
        try check(objects)
        try refuseOtherFolders()
        try refuseLeftovers()
        try refuseUnknownSettings()
        try refuseSubmodules()

        let settings = try settings()
        guard let own = settings["LocalGitStorageDir"], SafetyFS.realPath(own) == SafetyFS.realPath(path + "/.git"),
            let used = settings["LfsStorageDir"], SafetyFS.realPath(used) == SafetyFS.realPath(storage),
            (settings["LocalReferenceDirs"] ?? "").isEmpty
        else { throw ToolError("divide os arquivos do Git LFS com outros repositórios") }
        // The cleaning asks `origin`, which is not always the first one listed.
        guard let endpoint = settings["Endpoint (origin)"] ?? settings["Endpoint"] else {
            throw ToolError("não tem um servidor com as cópias dos arquivos")
        }
        // With a folder or a disk in place of a server, Git LFS says that every file was
        // verified without looking.
        guard let server = Self.server(endpoint) else {
            throw ToolError("o Git LFS não consegue conferir as cópias em um servidor deste tipo")
        }

        let ids = try unused()
        guard !ids.isEmpty else { return nil }
        let size = ids.reduce(Int64(0)) { sum, id in
            var info = stat()
            let file = "\(objects)/\(id.prefix(2))/\(id.dropFirst(2).prefix(2))/\(id)"
            return lstat(file, &info) == 0 ? sum + Int64(info.st_blocks) * 512 : sum
        }
        return ToolItem(
            tool: .gitLFS, program: program, arguments: Tool.gitLFS.arguments, directory: path, folder: storage,
            folderSize: size, size: size, removals: ids.sorted(), server: server,
            identity: try ToolScanner.identity(storage))
    }

    private func run(_ program: String, _ arguments: [String], limit: ToolRunner.Limit) throws -> String {
        let result = try runner.run(program, arguments, in: path, limit: limit, extra: Self.environment)
        guard result.status == 0 else {
            throw ToolError("o Git LFS não conseguiu ler este repositório (código \(result.status))")
        }
        return String(decoding: result.stdout, as: UTF8.self)
    }

    // MARK: - Other repositories

    /// The simulation of Git LFS also goes into every worktree, and Git into every
    /// submodule. Each one has a configuration of its own, that is not read here.
    private func refuseOtherFolders() throws {
        if case .success = SafetyFS.lstat(path + "/.git/commondir") { throw Self.others }
        for name in ["worktrees", "modules"] {
            let folder = path + "/.git/" + name
            guard case .success = SafetyFS.lstat(folder) else { continue }
            guard case .success(let listing) = FileSystem.list(folder), listing.entries.isEmpty else { throw Self.others }
        }
    }

    private static let others = ToolError("tem outras cópias de trabalho ou submódulos, que a Faxina não confere")

    /// The ones that Git knows about, even with no folder in `.git/modules`.
    private func refuseSubmodules() throws {
        for arguments in [["ls-files", "--stage", "-z"], ["ls-tree", "-r", "-z", "HEAD"]] {
            let entries = try run(Self.git, arguments, limit: .question).utf8.split(separator: 0)
            if entries.contains(where: { $0.starts(with: "160000 ".utf8) }) { throw Self.others }
        }
    }

    /// Git LFS deletes what an interrupted download left here, even when only asked to
    /// simulate. A scan changes nothing, so it does not ask.
    private func refuseLeftovers() throws {
        var pending = [path + "/.git/lfs/tmp"]
        while let folder = pending.popLast() {
            guard case .success = SafetyFS.lstat(folder) else { continue }
            guard case .success(let listing) = FileSystem.list(folder),
                listing.entries.allSatisfy({ $0.kind == .directory })
            else { throw ToolError("tem restos de um download interrompido do Git LFS") }
            pending += listing.entries.map { folder + "/" + $0.name }
        }
    }

    // MARK: - Configuration

    private func refuseUnknownSettings() throws {
        let output = try run(Self.git, ["config", "--list", "--show-scope", "--includes", "-z"], limit: .question)
        let fields = output.split(separator: "\0", omittingEmptySubsequences: false)
        for index in stride(from: 0, to: fields.count - 1, by: 2) where fields[index] != "command" {
            let parts = fields[index + 1].split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            let value = parts.count > 1 ? String(parts[1]) : ""
            // The user's own settings may name programs, but not skip the verification.
            let isOwn = ["local", "worktree"].contains(fields[index])
            let last = parts[0].lowercased().split(separator: ".").last.map(String.init) ?? ""
            if Self.verification.contains(last) || (isOwn && !Self.isHarmless(key: String(parts[0]), value: value)) {
                throw ToolError("a configuração dele tem algo que a Faxina não reconhece (\(parts[0]))")
            }
        }
    }

    /// Settings that change who is asked about the copies, or whether anyone is.
    private static let verification: Set<String> = ["standalonetransferagent", "sshtransfer", "pruneremotetocheck"]

    /// Settings of a repository that name no program, and send nothing to another server
    /// than the one shown. `core.hooksPath` and `core.fsmonitor` are replaced by ours.
    private static let harmless: Set<String> = [
        "core.repositoryformatversion", "core.filemode", "core.bare", "core.logallrefupdates", "core.ignorecase",
        "core.precomposeunicode", "core.symlinks", "core.autocrlf", "core.safecrlf", "core.eol", "core.quotepath",
        "core.longpaths", "core.untrackedcache", "core.preloadindex", "core.compression", "core.bigfilethreshold",
        "core.commitgraph", "core.multipackindex", "core.hookspath", "core.fsmonitor", "extensions.objectformat",
        "commit.gpgsign", "tag.gpgsign", "pull.rebase", "pull.ff", "push.default", "push.autosetupremote",
        "push.followtags", "fetch.prune", "merge.ff", "merge.conflictstyle", "rebase.autostash", "rebase.autosquash",
        "rerere.enabled", "init.defaultbranch", "gc.auto", "index.version", "http.postbuffer",
        "lfs.url", "lfs.repositoryformatversion", "lfs.locksverify", "lfs.concurrenttransfers",
        "lfs.activitytimeout", "lfs.dialtimeout", "lfs.fetchinclude", "lfs.fetchexclude", "lfs.fetchrecentrefsdays",
        "lfs.fetchrecentcommitsdays", "lfs.fetchrecentremoterefs", "lfs.fetchrecentalways", "lfs.pruneoffsetdays",
    ]

    /// The same for the ones with a name in the middle: the first part and the last.
    private static let harmlessNamed: [String: Set<String>] = [
        "remote": ["url", "pushurl", "fetch", "tagopt", "prune", "lfsurl", "lfspushurl", "gh-resolved"],
        "lfs": ["access", "locksverify"],
    ]

    /// Exactly what `git lfs install --local` writes: any other command of Git LFS here
    /// would run too, `git-lfs uninstall` included.
    private static let filters: [String: Set<String>] = [
        "clean": ["git-lfs clean -- %f"],
        "smudge": ["git-lfs smudge -- %f", "git-lfs smudge --skip -- %f"],
        "process": ["git-lfs filter-process", "git-lfs filter-process --skip"],
    ]

    static func isHarmless(key: String, value: String) -> Bool {
        let key = key.lowercased()
        if harmless.contains(key) || ["branch.", "user.", "color."].contains(where: key.hasPrefix) { return true }
        let parts = key.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 3, let last = parts.last else { return false }
        if key.hasPrefix("filter.lfs."), parts.count == 3 {
            return last == "required" || filters[last]?.contains(value) == true
        }
        return harmlessNamed[parts[0]]?.contains(last) == true
    }

    /// `git-lfs env`, up to the first line of each name.
    private func settings() throws -> [String: String] {
        var result: [String: String] = [:]
        for line in try run(program, ["env"], limit: .question).split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, result[String(parts[0])] == nil else { continue }
            result[String(parts[0])] = String(parts[1])
        }
        return result
    }

    /// Only the name of the server: an address may carry a password. `nil` when it is not
    /// one that answers questions. The address is also a web one for `git@server:path`.
    static func server(_ endpoint: String) -> String? {
        let address = URLComponents(string: endpoint.components(separatedBy: " (auth=")[0])
        guard ["http", "https"].contains(address?.scheme?.lowercased()), let host = address?.host, !host.isEmpty
        else { return nil }
        return host
    }

    // MARK: - Simulation

    private func unused() throws -> [String] {
        let output = try run(
            program, ["prune", "--dry-run", "--verbose", "--no-verify-remote", "--no-verify-unreachable"],
            limit: .simulation)
        guard let ids = Self.objects(output) else {
            throw ToolError("a simulação do Git LFS não listou todos os arquivos")
        }
        return ids
    }

    /// Lines such as ` * <64 hexadecimal digits> (3.0 MB)`, some of them repeated. `nil`
    /// when they are not as many as the summary says: `5 local objects, 1 retained, done.`
    static func objects(_ output: String) -> [String]? {
        let lines = output.split(whereSeparator: \.isNewline)
        guard let summary = lines.last(where: { $0.contains(" local object") && $0.hasSuffix("done.") }) else { return nil }
        let counts = summary.split(separator: ",").map { $0.split(separator: " ") }
        guard counts.count == 3, counts[0].count == 3, counts[1].count == 2, counts[1][1] == "retained",
            let local = Int(counts[0][0]), let retained = Int(counts[1][0])
        else { return nil }
        let ids = Set(lines.compactMap { line -> String? in
            let words = line.split(separator: " ")
            guard words.count >= 2, words[0] == "*", words[1].utf8.count == 64,
                words[1].utf8.allSatisfy({ (0x30...0x39).contains($0) || (0x61...0x66).contains($0) })
            else { return nil }
            return String(words[1])
        })
        return ids.count == local - retained ? ids.sorted() : nil
    }
}
