import Foundation

public enum ActionKind: String, Codable, Sendable {
    case delete, trash, clone, archive
    /// Something that starts with the Mac. Never in a rule.
    case turnOff, turnOn
}

/// A rule that selects regenerable folders.
public struct Rule: Codable, Sendable, Identifiable, Equatable {
    public struct Match: Codable, Sendable, Equatable {
        /// Exact folder name, e.g. "node_modules".
        public var dirName: String
        public init(dirName: String) { self.dirName = dirName }
    }

    public struct Require: Codable, Sendable, Equatable {
        /// At least one of these files must sit next to the matched folder.
        public var siblings: [String]
        /// When non-empty, one of these must exist next to the folder or in an
        /// ancestor up to the scan root. Without one the action falls back to `.trash`.
        public var lockfiles: [String]?
        /// Inside a Git repository the folder must be ignored.
        public var gitIgnored: Bool

        public init(siblings: [String], lockfiles: [String]? = nil, gitIgnored: Bool = true) {
            self.siblings = siblings
            self.lockfiles = lockfiles
            self.gitIgnored = gitIgnored
        }
    }

    public var id: String
    public var match: Match
    public var require: Require
    public var action: ActionKind
    /// Human hint shown to the user, in Portuguese.
    public var regenerate: String?

    public init(id: String, match: Match, require: Require, action: ActionKind, regenerate: String? = nil) {
        self.id = id
        self.match = match
        self.require = require
        self.action = action
        self.regenerate = regenerate
    }
}

public struct Config: Codable, Sendable, Equatable {
    /// Folders to scan. `~` is expanded by `ConfigStore`.
    public var roots: [String]
    /// Never touched, nor anything below them.
    public var protectedPaths: [String]
    public var idleDays: Int
    public var rules: [Rule]
    /// Folders where large files are looked for. Apart from `roots`: personal
    /// files are only read where the person asked for it.
    public var fileRoots: [String]?

    public init(
        roots: [String], protectedPaths: [String], idleDays: Int, rules: [Rule], fileRoots: [String]? = nil
    ) {
        self.roots = roots
        self.protectedPaths = protectedPaths
        self.idleDays = idleDays
        self.rules = rules
        self.fileRoots = fileRoots
    }
}
