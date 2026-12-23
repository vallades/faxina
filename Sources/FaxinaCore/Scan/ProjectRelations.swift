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
            while Self.isSubmodule(found), let outer = repository(of: FileSystem.parent(of: found)) {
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

    /// Last commit, checkout, merge or reset, in this checkout or in a linked
    /// worktree. It catches work that leaves no newer file behind.
    static func lastGitOperation(in repository: String) -> Date? {
        guard let gitDirectory = gitDirectory(of: repository) else { return nil }
        var directories = [gitDirectory]
        let worktrees = FileSystem.join(gitDirectory, "worktrees")
        if case .success(let listing) = FileSystem.list(worktrees) {
            directories += listing.entries.map { FileSystem.join(worktrees, $0.name) }
        }
        return directories
            .compactMap { FileSystem.modificationDate(FileSystem.join($0, "logs/HEAD")) }
            .max()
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

    private static func isSubmodule(_ repository: String) -> Bool {
        !FileSystem.isDirectory(FileSystem.join(repository, ".git"))
            && gitDirectory(of: repository)?.contains("/.git/modules/") == true
    }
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
