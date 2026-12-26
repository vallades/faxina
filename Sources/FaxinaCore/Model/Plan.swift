import Foundation

public enum Risk: String, Codable, Sendable {
    case low, medium
}

/// Snapshot used to detect changes between scan and apply.
public struct FileIdentity: Codable, Sendable, Equatable {
    public var device: UInt64
    public var inode: UInt64
    public var changeTime: Date

    public init(device: UInt64, inode: UInt64, changeTime: Date) {
        self.device = device
        self.inode = inode
        self.changeTime = changeTime
    }
}

public struct Candidate: Codable, Sendable, Identifiable, Equatable {
    public var id: String
    public var ruleID: String
    public var path: String
    public var projectPath: String
    public var action: ActionKind
    /// Sum of allocated blocks of every entry.
    public var apparentSize: Int64
    /// Allocated blocks counting hard links and APFS clones once across the whole scan.
    public var realSize: Int64
    public var lastActivity: Date
    public var howToRecreate: String?
    public var reason: String
    public var risk: Risk
    public var identity: FileIdentity

    public init(
        id: String, ruleID: String, path: String, projectPath: String, action: ActionKind,
        apparentSize: Int64, realSize: Int64, lastActivity: Date, howToRecreate: String?,
        reason: String, risk: Risk, identity: FileIdentity
    ) {
        self.id = id
        self.ruleID = ruleID
        self.path = path
        self.projectPath = projectPath
        self.action = action
        self.apparentSize = apparentSize
        self.realSize = realSize
        self.lastActivity = lastActivity
        self.howToRecreate = howToRecreate
        self.reason = reason
        self.risk = risk
        self.identity = identity
    }
}

public struct Skipped: Codable, Sendable, Equatable {
    public var path: String
    public var reason: String
    /// It was left out for not being read, so there may be something to find in it.
    /// Absent otherwise, and in plans saved before this existed.
    public var unread: Bool?

    public init(path: String, reason: String, unread: Bool = false) {
        self.path = path
        self.reason = reason
        self.unread = unread ? true : nil
    }
}

public struct Plan: Codable, Sendable, Identifiable, Equatable {
    public static let currentVersion = 1

    public var version: Int
    public var id: String
    public var createdAt: Date
    public var roots: [String]
    public var candidates: [Candidate]
    public var skipped: [Skipped]

    public init(
        version: Int = Plan.currentVersion, id: String, createdAt: Date, roots: [String],
        candidates: [Candidate], skipped: [Skipped]
    ) {
        self.version = version
        self.id = id
        self.createdAt = createdAt
        self.roots = roots
        self.candidates = candidates
        self.skipped = skipped
    }
}
