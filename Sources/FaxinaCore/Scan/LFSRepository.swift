import Foundation

/// The old Git LFS files of one repository.
///
/// A repository may come from anywhere, and its configuration can name programs that Git
/// runs. The ones that do are left out.
struct LFSRepository {
    let path: String
    let program: String
    let runner: ToolRunner

    static let git = "/usr/bin/git"

    static let environment = [
        "LC_ALL": "C",
        "GIT_TERMINAL_PROMPT": "0", "GCM_INTERACTIVE": "never", "SSH_ASKPASS_REQUIRE": "never",
        "GIT_NO_LAZY_FETCH": "1", "GIT_OPTIONAL_LOCKS": "0", "GIT_ALLOW_PROTOCOL": "file:git:http:https:ssh",
        // These win over the repository's own, for every Git that runs below this one.
        "GIT_CONFIG_COUNT": "3",
        "GIT_CONFIG_KEY_0": "core.hooksPath", "GIT_CONFIG_VALUE_0": "/dev/null",
        "GIT_CONFIG_KEY_1": "core.fsmonitor", "GIT_CONFIG_VALUE_1": "false",
        // Always asks the server through the documented interface, that says what it lacks.
        "GIT_CONFIG_KEY_2": "lfs.sshtransfer", "GIT_CONFIG_VALUE_2": "never",
    ]

    /// `nil` when there is nothing old in it. Simulates only, without the network.
    func item(check: (String) throws -> Void) throws -> ToolItem? {
        let storage = path + "/.git/lfs"
        let objects = storage + "/objects"
        try check(path)
        try check(objects)
        try refusePrograms()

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

    // MARK: - Configuration

    private func refusePrograms() throws {
        let output = try run(Self.git, ["config", "--list", "--show-scope", "--includes", "-z"], limit: .question)
        let fields = output.split(separator: "\0", omittingEmptySubsequences: false)
        for index in stride(from: 0, to: fields.count - 1, by: 2) where fields[index] != "command" {
            let parts = fields[index + 1].split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            let value = parts.count > 1 ? String(parts[1]) : ""
            // The user's own settings may name programs, but not skip the verification.
            let isOwn = ["local", "worktree"].contains(fields[index])
            let last = parts[0].lowercased().split(separator: ".").last.map(String.init) ?? ""
            if Self.verification.contains(last) || (isOwn && Self.mayRunPrograms(key: String(parts[0]), value: value)) {
                throw ToolError("a configuração do repositório muda como o Git trabalha (\(parts[0]))")
            }
        }
    }

    /// Settings, by their last part, whose value is a program or that lead to one.
    private static let programs: Set<String> = [
        "sshcommand", "askpass", "gitproxy", "helper", "program", "textconv", "command", "external", "clean", "smudge",
        "process", "driver", "standalonetransferagent", "vcs", "uploadpack", "receivepack", "editor", "pager",
        "alternaterefscommand", "worktree", "storage", "path", "cmd", "sslkey", "sslcert",
    ]

    /// Settings that change who is asked about the copies, or whether anyone is.
    private static let verification: Set<String> = ["standalonetransferagent", "sshtransfer", "pruneremotetocheck"]

    static func mayRunPrograms(key: String, value: String) -> Bool {
        let key = key.lowercased()
        // What `git lfs install --local` writes.
        if key.hasPrefix("filter.lfs."), value.hasPrefix("git-lfs "), !value.contains(where: { ";|&$`<>\n(".contains($0) }) {
            return false
        }
        if ["lfs.customtransfer.", "lfs.extension.", "alias."].contains(where: key.hasPrefix) { return true }
        return programs.contains(String(key.split(separator: ".").last ?? ""))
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
        return Self.objects(output)
    }

    /// Lines such as ` * <64 hexadecimal digits> (3.0 MB)`.
    static func objects(_ output: String) -> [String] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let words = line.split(separator: " ")
            guard words.count >= 2, words[0] == "*", words[1].utf8.count == 64,
                words[1].utf8.allSatisfy({ (0x30...0x39).contains($0) || (0x61...0x66).contains($0) })
            else { return nil }
            return String(words[1])
        }
    }
}
