import Foundation

/// The configured protected paths, compared case-insensitively: on the default
/// macOS volume "Foo" and "foo" are the same folder, and protecting too much is safe.
struct ProtectedPaths: Sendable {
    private let keys: [String]

    init(_ paths: [String]) {
        var keys: Set<String> = []
        for path in paths {
            let standardized = (path as NSString).standardizingPath
            // The entry itself (its parents resolved) and, if it is a link, its target.
            if let parent = FileSystem.realPath(FileSystem.parent(of: standardized)) {
                keys.insert(Self.key(FileSystem.join(parent, (standardized as NSString).lastPathComponent)))
            }
            if let target = FileSystem.realPath(standardized) {
                keys.insert(Self.key(target))
            }
            keys.insert(Self.key(standardized))
        }
        self.keys = Array(keys)
    }

    /// `path` is protected or lives below a protected path.
    func covers(_ path: String) -> Bool {
        let key = Self.key(path)
        return keys.contains { key == $0 || key.hasPrefix($0 + "/") }
    }

    /// Something protected lives below `path`.
    func isContained(in path: String) -> Bool {
        let prefix = Self.key(path) + "/"
        return keys.contains { $0.hasPrefix(prefix) }
    }

    private static func key(_ path: String) -> String {
        var key = path.lowercased()
        while key.hasSuffix("/") { key.removeLast() }
        return key
    }
}

/// A folder that matched a rule and has one of the required siblings.
struct RuleMatch: Sendable {
    var path: String
    var parent: String
    var rule: Rule
    /// Scan root it was found under.
    var root: String
}

/// The rules by folder name, shared by the walk and the activity check so both
/// agree on which folders are generated.
struct RuleIndex: Sendable {
    private let byName: [String: [Rule]]

    init(_ rules: [Rule]) {
        byName = Dictionary(grouping: rules, by: \.match.dirName)
    }

    func hasRule(named name: String) -> Bool { byName[name] != nil }

    /// First rule for a folder `name` in `parent` that finds a required sibling.
    func rule(named name: String, in parent: String, listing: FileSystem.Listing) -> Rule? {
        byName[name]?.first { rule in
            rule.require.siblings.contains { sibling in
                listing.entries.contains { entry in
                    entry.name == sibling
                        && (entry.kind == .file
                            || (entry.kind == .symbolicLink
                                && FileSystem.isFile(FileSystem.join(parent, sibling))))
                }
            }
        }
    }
}

struct DependencyWalker: Sendable {
    struct Output: Sendable {
        var matches: [RuleMatch] = []
        var skipped: [Skipped] = []
    }

    private struct Folder: Sendable {
        var path: String
        var root: String
    }

    private struct Visit: Sendable {
        var subfolders: [Folder] = []
        var output = Output()
    }

    let rules: [Rule]
    let protected: ProtectedPaths

    /// `roots` must be canonical and must not contain one another.
    func walk(roots: [String], progress: ProgressReporter) -> Output {
        let index = RuleIndex(rules)
        var output = Output()
        var frontier = roots.map { Folder(path: $0, root: $0) }
        var visited = 0

        // Level by level, each level listed in parallel.
        while !frontier.isEmpty, !progress.isCancelled {
            let visits = parallelMap(frontier) { progress.isCancelled ? Visit() : visit($0, index: index) }
            visited += frontier.count
            frontier = []
            for visit in visits {
                frontier += visit.subfolders
                output.matches += visit.output.matches
                output.skipped += visit.output.skipped
            }
            progress.report("Procurando: \(visited) pastas analisadas, \(output.matches.count) encontradas")
        }
        return output
    }

    private func visit(_ folder: Folder, index: RuleIndex) -> Visit {
        var visit = Visit()
        let listing: FileSystem.Listing
        switch FileSystem.list(folder.path) {
        case .success(let value):
            listing = value
        case .failure(.vanished):
            return visit
        case .failure(.unreadable):
            visit.output.skipped.append(
                Skipped(path: folder.path, reason: "Não foi possível ler a pasta (sem permissão ou ainda no iCloud): não foi analisada.",
                    unread: true))
            return visit
        }
        if listing.errors > 0 {
            visit.output.skipped.append(
                Skipped(path: folder.path, reason: "A pasta não pôde ser lida por completo.", unread: true))
        }

        // Only real directories: symbolic links are never followed.
        for entry in listing.entries where entry.kind == .directory && entry.name != ".git" {
            let path = FileSystem.join(folder.path, entry.name)
            if protected.covers(path) {
                visit.output.skipped.append(
                    Skipped(path: path, reason: "Caminho protegido pela configuração: não foi analisado."))
                continue
            }
            guard index.hasRule(named: entry.name) else {
                visit.subfolders.append(Folder(path: path, root: folder.root))
                continue
            }
            // A folder with a rule's name is never entered, matched or not.
            if let rule = index.rule(named: entry.name, in: folder.path, listing: listing) {
                visit.output.matches.append(
                    RuleMatch(path: path, parent: folder.path, rule: rule, root: folder.root))
            }
        }
        return visit
    }
}
