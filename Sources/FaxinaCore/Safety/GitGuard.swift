import Foundation

public enum GitStatus: Equatable, Sendable {
    case notARepository
    /// Nothing tracked inside and either ignored by name or holding nothing Git
    /// would add.
    case ignored
    case notIgnored
    case hasTrackedFiles
    /// The folder is itself a repository.
    case isRepository
    /// A repository lives inside, at the given folder.
    case containsRepository(String)
    /// Git could not answer. The message is in Portuguese.
    case unknown(String)
}

public struct GitGuard: Sendable {
    public let executableURL: URL
    /// Limit for each git invocation.
    public let timeout: TimeInterval

    public init() {
        self.init(executableURL: URL(fileURLWithPath: "/usr/bin/git"))
    }

    public init(executableURL: URL, timeout: TimeInterval = 60) {
        self.executableURL = executableURL
        self.timeout = timeout
    }

    /// Git state of `directory`, as far as removing it is concerned.
    ///
    /// Decisions, all erring towards keeping the folder:
    /// - A repository anywhere inside (any depth, `.git` directory or file, or a
    ///   bare repository) yields `.containsRepository`, and the folder being one
    ///   itself `.isRepository`, even when the folder is ignored, not ignored or
    ///   outside any repository. Such a clone
    ///   may hold uncommitted files, stashes or unpushed commits; proving that it
    ///   does not is error prone and would run git with a config we do not trust.
    ///   This includes git dependencies checked out into `node_modules` and
    ///   editable installs under `.venv/src`.
    /// - Tracked files are looked for in *every* enclosing repository, not only
    ///   the nearest one.
    /// - A folder that `git check-ignore` does not confirm is still `.ignored`
    ///   when it has no tracked file and no untracked file that is not ignored,
    ///   as with a virtual environment that carries its own `.gitignore` (`*`).
    public func status(of directory: URL) -> GitStatus {
        do {
            return try evaluate(directory)
        } catch let problem as Problem {
            return .unknown(problem.message)
        } catch let found as Repository {
            return .containsRepository(found.path)
        } catch {
            return .unknown("não foi possível executar o Git: \(SystemMessage.describe(error))")
        }
    }

    private struct Problem: Error {
        var message: String
        init(_ message: String) { self.message = message }
    }

    private struct Repository: Error {
        var path: String
    }

    private func evaluate(_ directory: URL) throws -> GitStatus {
        let components = try physicalComponents(of: directory)
        let path = SafetyFS.join(components)
        if components.contains(where: isDotGit) {
            throw Problem("a pasta está dentro de um diretório .git")
        }

        // Depths (number of components) of the enclosing folders that hold a
        // `.git`, nearest first. The folder itself counts.
        var repositories: [Int] = []
        for depth in stride(from: components.count, through: 0, by: -1) {
            let marker = SafetyFS.join(components.prefix(depth) + [".git"])
            switch SafetyFS.lstat(marker) {
            case .success: repositories.append(depth)
            case .failure(let error) where error.isMissing: break
            case .failure(let error): throw Problem(error.describe(marker))
            }
        }

        guard let nearest = repositories.first else {
            // No `.git` anywhere above; git must agree (it may be a bare repository).
            let result = try git(["rev-parse", "--git-dir"], in: path)
            guard result.status == 128, result.stdout.isEmpty,
                  result.errorText.contains("not a git repository")
            else { throw Problem("resposta inesperada do git rev-parse (\(result.summary))") }
            try refuseNestedRepositories(in: path)
            return .notARepository
        }

        for depth in repositories {
            let repository = SafetyFS.join(components.prefix(depth))
            try confirmWorkTree(repository)
            if try hasTrackedFiles(repository: repository, below: Array(components.dropFirst(depth))) {
                return .hasTrackedFiles
            }
        }

        if nearest == components.count {
            return .isRepository
        }

        let relative = "./" + components.dropFirst(nearest).joined(separator: "/")
        let result = try git(
            ["check-ignore", "-q", "--", relative],
            in: SafetyFS.join(components.prefix(nearest)))
        switch result.status {
        case 1 where result.stdout.isEmpty:
            try refuseNestedRepositories(in: path)
            return try hasAddableFiles(in: path) ? .notIgnored : .ignored
        case 0 where result.stdout.isEmpty && result.stderr.isEmpty:
            try refuseNestedRepositories(in: path)
            return .ignored
        default:
            throw Problem("resposta inesperada do git check-ignore (\(result.summary))")
        }
    }

    /// Whether something below `directory` is untracked and not ignored. Run from
    /// inside the folder, so no path has to be spelled the way Git stores it.
    private func hasAddableFiles(in directory: String) throws -> Bool {
        let result = try git(["ls-files", "-z", "--others", "--exclude-standard"], in: directory)
        guard result.status == 0, result.stdout.isEmpty || result.stdout.last == 0 else {
            throw Problem("resposta inesperada do git ls-files (\(result.summary))")
        }
        if !result.stdout.isEmpty { return true }
        // "Nothing to add" is only believed when git had nothing to complain about.
        if !result.stderr.isEmpty {
            throw Problem("o git ls-files avisou de um problema (\(result.summary))")
        }
        return false
    }

    /// Physical path with the names as stored on disk, so that git sees the same
    /// spelling as the index regardless of how the caller wrote it.
    private func physicalComponents(of directory: URL) throws -> [String] {
        guard let written = SafetyFS.components(of: directory) else {
            throw Problem("o caminho não é absoluto")
        }
        let path = SafetyFS.join(written)
        let descriptor = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
            throw Problem("não foi possível abrir a pasta \(path): \(SystemMessage.describe(errno: errno))")
        }
        defer { close(descriptor) }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(descriptor, F_GETPATH, &buffer) != -1 else {
            throw Problem("não foi possível resolver o caminho \(path): \(SystemMessage.describe(errno: errno))")
        }
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return SafetyFS.split(String(decoding: bytes, as: UTF8.self))
    }

    /// Guards against a broken `.git` that makes git silently use a repository
    /// further up.
    private func confirmWorkTree(_ repository: String) throws {
        let result = try git(["rev-parse", "--show-toplevel"], in: repository)
        guard result.status == 0, result.stdout.last == UInt8(ascii: "\n"),
              case .success(let reported) = SafetyFS.stat(
                  String(decoding: result.stdout.dropLast(), as: UTF8.self)),
              case .success(let expected) = SafetyFS.stat(repository),
              reported.id == expected.id
        else { throw Problem("não foi possível ler o repositório em \(repository) (\(result.summary))") }
    }

    private func hasTrackedFiles(repository: String, below relative: [String]) throws -> Bool {
        // Git pathspecs can ignore case but not Unicode normalization, so
        // non-ASCII paths are matched here against the whole index.
        let filterHere = !relative.allSatisfy { $0.utf8.allSatisfy { $0 < 0x80 } }
        var arguments = ["ls-files", "-z"]
        if !filterHere && !relative.isEmpty {
            arguments += ["--", ":(top,icase,literal)" + relative.joined(separator: "/")]
        }
        let result = try git(arguments, in: repository)
        guard result.status == 0, result.stdout.isEmpty || result.stdout.last == 0 else {
            throw Problem("resposta inesperada do git ls-files (\(result.summary))")
        }

        let found: Bool
        if filterHere {
            let wanted = SafetyFS.folded(relative)
            found = result.stdout.split(separator: 0).contains { entry in
                let parts = SafetyFS.split(String(decoding: entry, as: UTF8.self))
                return SafetyFS.folded(Array(parts.prefix(wanted.count))) == wanted
            }
        } else {
            found = !result.stdout.isEmpty
        }
        // "Nothing tracked" is only believed when git had nothing to complain about.
        if !found && !result.stderr.isEmpty {
            throw Problem("o git ls-files avisou de um problema (\(result.summary))")
        }
        return found
    }

    // MARK: - Nested repositories

    private func isDotGit(_ name: String) -> Bool {
        name.lowercased() == ".git"
    }

    /// Walks the folder without following links. Anything unreadable fails.
    private func refuseNestedRepositories(in root: String) throws {
        var pending = [root]
        while let current = pending.popLast() {
            guard let stream = opendir(current) else {
                throw Problem("não foi possível ler \(current): \(SystemMessage.describe(errno: errno))")
            }
            defer { closedir(stream) }
            // Entries that together make up a bare repository.
            var bareMarkers = Set<String>()
            while true {
                errno = 0
                guard let entry = readdir(stream) else {
                    if errno != 0 {
                        throw Problem("não foi possível ler \(current): \(SystemMessage.describe(errno: errno))")
                    }
                    break
                }
                let name = withUnsafeBytes(of: entry.pointee.d_name) { raw in
                    String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
                }
                if name == "." || name == ".." { continue }
                if isDotGit(name) { throw Repository(path: current) }

                var type = Int32(entry.pointee.d_type)
                if type == DT_UNKNOWN {
                    guard case .success(let info) = SafetyFS.lstat(current + "/" + name) else {
                        throw Problem("não foi possível inspecionar \(current)/\(name)")
                    }
                    type = info.isDirectory ? DT_DIR : DT_REG
                }
                if type == DT_DIR {
                    pending.append(current + "/" + name)
                    if name == "objects" || name == "refs" { bareMarkers.insert(name) }
                } else if name == "HEAD" {
                    bareMarkers.insert(name)
                }
            }
            if bareMarkers.count == 3 {
                throw Repository(path: current)
            }
        }
    }

    // MARK: - Running git

    private struct Output {
        var status: Int32
        var stdout: Data
        var stderr: Data

        var errorText: String { String(decoding: stderr, as: UTF8.self) }
        /// Git's own messages are in English, so only the exit code is shown.
        var summary: String { "código de saída \(status)" }
    }

    /// Runs git without a shell, hooks, fsmonitor, locks, network or prompts.
    private func git(_ arguments: [String], in directory: String) throws -> Output {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = [
            "--no-pager", "--no-optional-locks",
            "-c", "core.fsmonitor=false",
            "-c", "core.hooksPath=/dev/null",
            "-c", "core.untrackedCache=false",
            "-c", "core.precomposeunicode=true",
            "-C", directory,
        ] + arguments

        // Inherited GIT_* (GIT_DIR, GIT_INDEX_FILE...) would redirect the question.
        var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GIT_NO_LAZY_FETCH"] = "1"
        environment["LC_ALL"] = "C"
        process.environment = environment

        let output = Pipe()
        let errors = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = errors
        defer {
            try? output.fileHandleForReading.close()
            try? errors.fileHandleForReading.close()
        }
        try process.run()
        try? output.fileHandleForWriting.close()
        try? errors.fileHandleForWriting.close()

        // Both pipes are drained together so that neither can fill up and stall git.
        var descriptors = [output, errors].map {
            pollfd(fd: $0.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
        }
        var collected = [Data(), Data()]
        var chunk = [UInt8](repeating: 0, count: 65_536)
        let deadline = Date().addingTimeInterval(timeout)
        while descriptors.contains(where: { $0.fd >= 0 }) {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 {
                kill(process.processIdentifier, SIGKILL)
                process.waitUntilExit()
                throw Problem("o Git não respondeu em \(Int(timeout.rounded(.up)))s")
            }
            let ready = poll(&descriptors, nfds_t(descriptors.count), Int32(min(remaining * 1000, 1000)) + 1)
            if ready < 0 {
                if errno == EINTR { continue }
                kill(process.processIdentifier, SIGKILL)
                process.waitUntilExit()
                throw Problem("não foi possível ler a resposta do Git: \(SystemMessage.describe(errno: errno))")
            }
            for index in descriptors.indices where descriptors[index].revents != 0 {
                let count = read(descriptors[index].fd, &chunk, chunk.count)
                if count > 0 {
                    collected[index].append(contentsOf: chunk[0..<count])
                } else if count == 0 || errno != EINTR {
                    descriptors[index].fd = -1
                }
            }
        }
        process.waitUntilExit()
        guard process.terminationReason == .exit else {
            throw Problem("o Git foi encerrado por um sinal")
        }
        return Output(status: process.terminationStatus, stdout: collected[0], stderr: collected[1])
    }
}
