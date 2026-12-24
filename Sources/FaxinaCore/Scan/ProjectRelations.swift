import Foundation

/// Decides when two folders belong to the same project.
struct ProjectRelations: Sendable {
    private let home: String

    init(home: String = FileManager.default.homeDirectoryForCurrentUser.path) {
        self.home = FileSystem.realPath(home) ?? home
    }

    /// Nearest folder at or above `path` holding a `.git` (a folder in a clone, a
    /// file in worktrees and submodules). A repository at the home folder or above
    /// it (dotfiles) covers unrelated projects, so it does not count.
    func repository(of path: String) -> String? {
        var directory = path
        while !isHomeOrAbove(directory) {
            if FileSystem.exists(FileSystem.join(directory, ".git")) { return directory }
            directory = FileSystem.parent(of: directory)
        }
        return nil
    }

    /// The folder whose files tell whether `projectPath` is being worked on: the
    /// enclosing repository (the superproject, for a submodule), else the workspace
    /// that lists it, else itself.
    func activityUnit(of projectPath: String, root: String) -> String {
        if var found = repository(of: projectPath) {
            while let outer = repository(of: FileSystem.parent(of: found)),
                Self.isSubmodule(found) || Self.lists(outer, submodule: found)
            {
                found = outer
            }
            return found
        }
        var unit = projectPath
        var directory = projectPath
        while directory != root {
            let parent = FileSystem.parent(of: directory)
            if parent == directory { break }
            directory = parent
            if Workspace.declares(directory, member: projectPath, lockfile: nil) { unit = directory }
        }
        return unit
    }

    /// Every folder where a repository is being worked on: `repository` itself,
    /// the main checkout, the linked worktrees and those of its submodules.
    /// Uncommitted work in any of them is work on the project.
    func checkouts(of repository: String) -> Checkouts {
        var found = Checkouts(folders: [repository])
        guard let gitDirectory = Self.gitDirectory(of: repository),
              let resolved = FileSystem.realPath(gitDirectory),
              let common = Self.commonDirectory(of: resolved)
        else {
            found.errors += 1
            return found
        }
        // A linked worktree: the main checkout is somewhere else.
        if common != resolved { addMainCheckout(of: common, to: &found) }
        addLinkedWorktrees(of: common, to: &found)
        addSubmoduleWorktrees(under: FileSystem.join(common, "modules"), to: &found)
        return found
    }

    private func addMainCheckout(of common: String, to found: inout Checkouts) {
        if Self.coreSetting("bare", in: common)?.lowercased() == "true" { return }
        if let worktree = Self.coreSetting("worktree", in: common) {
            // Submodules say where their checkout is.
            add(Self.absolute(worktree, from: common), to: &found)
        } else if (common as NSString).lastPathComponent == ".git" {
            add(FileSystem.parent(of: common), to: &found)
        } else {
            // A separate git directory does not record its main checkout.
            found.errors += 1
        }
    }

    private func addLinkedWorktrees(of gitDirectory: String, to found: inout Checkouts) {
        let worktrees = FileSystem.join(gitDirectory, "worktrees")
        for entry in Self.subfolders(of: worktrees, errors: &found.errors) {
            let record = FileSystem.join(worktrees, entry)
            let pointer = FileSystem.join(record, "gitdir")
            // Holds the path of the `.git` file of the worktree, maybe relative.
            guard FileSystem.isFile(pointer),
                  let text = try? String(contentsOfFile: pointer, encoding: .utf8),
                  case let marker = text.trimmingCharacters(in: .newlines),
                  (marker as NSString).lastPathComponent == ".git"
            else {
                found.errors += 1
                continue
            }
            // A locked worktree may be on a drive that is not mounted right now.
            add(
                FileSystem.parent(of: Self.absolute(marker, from: record)), to: &found,
                missingIsError: FileSystem.exists(FileSystem.join(record, "locked")),
                needsMarker: true)
        }
    }

    /// Submodules keep their git directories under `modules`, nested as their
    /// paths are, and may have linked worktrees of their own.
    private func addSubmoduleWorktrees(under modules: String, to found: inout Checkouts) {
        for name in Self.subfolders(of: modules, errors: &found.errors) {
            let directory = FileSystem.join(modules, name)
            if FileSystem.isFile(FileSystem.join(directory, "HEAD")) {
                addLinkedWorktrees(of: directory, to: &found)
                addSubmoduleWorktrees(under: FileSystem.join(directory, "modules"), to: &found)
            } else {
                addSubmoduleWorktrees(under: directory, to: &found)
            }
        }
    }

    /// A folder that is gone (a prunable worktree) has nothing to say. One that
    /// is there and cannot be looked into counts as an error.
    private func add(
        _ folder: String, to found: inout Checkouts, missingIsError: Bool = false, needsMarker: Bool = false
    ) {
        var info = stat()
        guard lstat(folder, &info) == 0 else {
            if missingIsError || (errno != ENOENT && errno != ENOTDIR) { found.errors += 1 }
            return
        }
        // Links are not followed, and walking the home folder would say nothing.
        guard FileSystem.Kind(mode: info.st_mode) == .directory,
              let path = FileSystem.realPath(folder), !isHomeOrAbove(path)
        else {
            found.errors += 1
            return
        }
        // Still walked without its `.git`, but it may not be all there is.
        if needsMarker, !FileSystem.exists(FileSystem.join(path, ".git")) { found.errors += 1 }
        if !found.folders.contains(path) { found.folders.append(path) }
    }

    /// Last commit, checkout, merge or reset, in this checkout, the main one or a
    /// linked worktree. It catches work that leaves no newer file behind.
    static func lastGitOperation(in repository: String) -> Date? {
        guard let gitDirectory = gitDirectory(of: repository) else { return nil }
        let common = commonDirectory(of: gitDirectory) ?? gitDirectory
        var ignored = 0
        let worktrees = FileSystem.join(common, "worktrees")
        let directories =
            [gitDirectory, common]
            + subfolders(of: worktrees, errors: &ignored).map { FileSystem.join(worktrees, $0) }
        return directories
            .compactMap { FileSystem.modificationDate(FileSystem.join($0, "logs/HEAD")) }
            .max()
    }

    /// Older submodules keep a real `.git` folder; `.gitmodules` still names them.
    private static func lists(_ repository: String, submodule: String) -> Bool {
        let file = FileSystem.join(repository, ".gitmodules")
        guard FileSystem.isFile(file), let text = try? String(contentsOfFile: file, encoding: .utf8) else {
            return false
        }
        return text.split(whereSeparator: \.isNewline).contains { line in
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            return parts.count == 2 && parts[0] == "path" && FileSystem.join(repository, parts[1]) == submodule
        }
    }

    private func isHomeOrAbove(_ path: String) -> Bool {
        let directory = path.lowercased()
        let home = home.lowercased()
        return directory == "/" || directory.isEmpty || home == directory || home.hasPrefix(directory + "/")
    }

    private static func gitDirectory(of repository: String) -> String? {
        let marker = FileSystem.join(repository, ".git")
        if FileSystem.isDirectory(marker) { return marker }
        guard FileSystem.isFile(marker),
              let text = try? String(contentsOfFile: marker, encoding: .utf8),
              text.hasPrefix("gitdir:")
        else { return nil }
        let target = text.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespacesAndNewlines)
        return target.hasPrefix("/") ? target : FileSystem.join(repository, target)
    }

    /// The git directory shared by all checkouts: a linked worktree names it in
    /// `commondir`. `nil` when it is named there but cannot be found.
    private static func commonDirectory(of gitDirectory: String) -> String? {
        let pointer = FileSystem.join(gitDirectory, "commondir")
        guard FileSystem.exists(pointer) else {
            return FileSystem.isDirectory(gitDirectory) ? gitDirectory : nil
        }
        guard FileSystem.isFile(pointer),
              let text = try? String(contentsOfFile: pointer, encoding: .utf8)
        else { return nil }
        return FileSystem.realPath(absolute(text.trimmingCharacters(in: .newlines), from: gitDirectory))
    }

    private static func absolute(_ path: String, from directory: String) -> String {
        path.hasPrefix("/") ? path : FileSystem.join(directory, path)
    }

    /// Folders directly inside `directory`, which may well not exist.
    private static func subfolders(of directory: String, errors: inout Int) -> [String] {
        switch FileSystem.list(directory) {
        case .success(let listing):
            errors += listing.errors
            // A link is not followed, so what it stands for stays unknown.
            errors += listing.entries.count { $0.kind == .symbolicLink }
            return listing.entries.filter { $0.kind == .directory }.map(\.name)
        case .failure(.vanished):
            return []
        case .failure(.unreadable):
            errors += 1
            return []
        }
    }

    /// A value of the `[core]` section of the configuration, as Git writes it.
    private static func coreSetting(_ key: String, in gitDirectory: String) -> String? {
        let config = FileSystem.join(gitDirectory, "config")
        guard FileSystem.isFile(config), let text = try? String(contentsOfFile: config, encoding: .utf8)
        else { return nil }
        var inCore = false
        var value: String?
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                inCore = line.lowercased().hasPrefix("[core]")
                continue
            }
            let parts = line.split(separator: "=", maxSplits: 1)
            guard inCore, parts.count == 2,
                  parts[0].trimmingCharacters(in: .whitespaces).lowercased() == key
            else { continue }
            value = parts[1].trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        }
        return value
    }

    /// Its git directory is under `modules` of the superproject's, which is
    /// `.git` or, in a linked worktree of the superproject, `.git/worktrees/<name>`.
    private static func isSubmodule(_ repository: String) -> Bool {
        guard !FileSystem.isDirectory(FileSystem.join(repository, ".git")),
              let gitDirectory = gitDirectory(of: repository)
        else { return false }
        return gitDirectory.contains(/\/\.git\/(worktrees\/[^\/]+\/)?modules\//)
    }
}

/// The folders of one repository that hold work, and how many could not be checked.
struct Checkouts: Sendable {
    var folders: [String]
    var errors = 0
}

/// Workspace declarations of npm/Yarn/Bun, pnpm and uv. Only what is needed to
/// list members is read; anything not understood counts as "not a member".
enum Workspace {
    private enum Kind: CaseIterable {
        case packageJSON, pnpm, uv

        init?(lockfile: String) {
            switch lockfile {
            case "package-lock.json", "npm-shrinkwrap.json", "yarn.lock", "bun.lock", "bun.lockb": self = .packageJSON
            case "pnpm-lock.yaml": self = .pnpm
            case "uv.lock": self = .uv
            default: return nil
            }
        }
    }

    /// Whether `root` declares a workspace that lists `member`. With a `lockfile`,
    /// only the declaration of the tool that writes it is read.
    static func declares(_ root: String, member: String, lockfile: String?) -> Bool {
        let prefix = FileSystem.join(root, "")
        guard member.hasPrefix(prefix) else { return false }
        let relative = member.dropFirst(prefix.count).split(separator: "/").map(String.init)
        let kinds = lockfile.map { Kind(lockfile: $0).map { [$0] } ?? [] } ?? Kind.allCases
        return kinds.contains { includes(patterns(of: $0, in: root), relative) }
    }

    private static func includes(
        _ patterns: (members: [String], excluded: [String]), _ path: [String]
    ) -> Bool {
        func matches(_ pattern: String) -> Bool {
            let parts = pattern.split(separator: "/").map(String.init).filter { $0 != "." }
            return glob(parts[...], path[...])
        }
        let negated = patterns.members.filter { $0.hasPrefix("!") }.map { String($0.dropFirst()) }
        return patterns.members.contains { !$0.hasPrefix("!") && matches($0) }
            && !(negated + patterns.excluded).contains(where: matches)
    }

    /// `*` stays within one folder name, `**` spans any number of them.
    private static func glob(_ pattern: ArraySlice<String>, _ path: ArraySlice<String>) -> Bool {
        guard let first = pattern.first else { return path.isEmpty }
        if first == "**" {
            return glob(pattern.dropFirst(), path) || (!path.isEmpty && glob(pattern, path.dropFirst()))
        }
        guard let name = path.first, fnmatch(first, name, 0) == 0 else { return false }
        return glob(pattern.dropFirst(), path.dropFirst())
    }

    private static func patterns(of kind: Kind, in root: String) -> (members: [String], excluded: [String]) {
        func read(_ name: String) -> String? {
            let path = FileSystem.join(root, name)
            guard FileSystem.isFile(path) else { return nil }
            return try? String(contentsOfFile: path, encoding: .utf8)
        }
        switch kind {
        case .packageJSON:
            guard let text = read("package.json"),
                  let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
            else { return ([], []) }
            let value = object["workspaces"]
            let list = value as? [String] ?? (value as? [String: Any])?["packages"] as? [String]
            return (list ?? [], [])
        case .pnpm:
            return (read("pnpm-workspace.yaml").map(yamlPackages) ?? [], [])
        case .uv:
            guard let text = read("pyproject.toml") else { return ([], []) }
            return (
                tomlArray("members", section: "tool.uv.workspace", in: text),
                tomlArray("exclude", section: "tool.uv.workspace", in: text))
        }
    }

    /// The `packages:` list, block (`- a`) or inline (`[a, b]`) style.
    private static func yamlPackages(_ text: String) -> [String] {
        var result: [String] = []
        var inside = false
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if inside, line.hasPrefix("-") {
                result.append(scalar(line.dropFirst()))
            } else if raw.hasPrefix("packages:") {
                inside = true
                let inline = line.dropFirst("packages:".count).trimmingCharacters(in: .whitespaces)
                if inline.hasPrefix("["), let end = inline.lastIndex(of: "]") {
                    result += inline[inline.index(after: inline.startIndex)..<end]
                        .split(separator: ",").map { scalar($0) }
                }
            } else {
                inside = false
            }
        }
        return result.filter { !$0.isEmpty }
    }

    private static func scalar(_ text: Substring) -> String {
        let value = text.trimmingCharacters(in: .whitespaces)
        if let quote = value.first, quote == "\"" || quote == "'" {
            return String(value.dropFirst().prefix { $0 != quote })
        }
        return value.components(separatedBy: " #")[0].trimmingCharacters(in: .whitespaces)
    }

    /// Strings of `key = [ ... ]` inside `[section]`.
    private static func tomlArray(_ key: String, section: String, in text: String) -> [String] {
        var current = ""
        var collected: String?
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") { continue }
            if collected == nil {
                if line.hasPrefix("["), let end = line.firstIndex(of: "]") {
                    current = line[line.index(after: line.startIndex)..<end].trimmingCharacters(in: .whitespaces)
                    continue
                }
                let parts = line.split(separator: "=", maxSplits: 1)
                guard current == section, parts.count == 2,
                      parts[0].trimmingCharacters(in: .whitespaces) == key
                else { continue }
                collected = parts[1].trimmingCharacters(in: .whitespaces)
            } else {
                collected! += " " + line
            }
            if collected!.contains("]") { break }
        }
        guard let collected, collected.hasPrefix("[") else { return [] }
        return collected.matches(of: /"([^"]*)"|'([^']*)'/).compactMap {
            ($0.output.1 ?? $0.output.2).map(String.init)
        }
    }
}
