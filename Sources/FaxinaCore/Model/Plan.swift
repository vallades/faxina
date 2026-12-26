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

extension Candidate {
    /// Deleting for good needs both the plan and the current scan to call it
    /// safe; everything else goes to the Trash.
    public static func removal(planned: Candidate, current: Candidate) -> ActionKind? {
        let removals: Set<ActionKind> = [.delete, .trash]
        guard removals.contains(planned.action), removals.contains(current.action) else { return nil }
        let certain = planned.action == .delete && current.action == .delete
            && planned.risk == .low && current.risk == .low
        return certain ? .delete : .trash
    }

    /// What `apply` would do with it: only certain things are deleted for good.
    public var proposedAction: ActionKind { Self.removal(planned: self, current: self) ?? action }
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
    /// `origin` of the plans put together by an assistant.
    public static let assistantOrigin = "assistant"

    public var version: Int
    public var id: String
    public var createdAt: Date
    public var roots: [String]
    public var candidates: [Candidate]
    public var skipped: [Skipped]
    /// Who chose what is in it. Absent when it is all that a scan found, and in plans
    /// saved before this existed.
    public var origin: String?

    public init(
        version: Int = Plan.currentVersion, id: String, createdAt: Date, roots: [String],
        candidates: [Candidate], skipped: [Skipped], origin: String? = nil
    ) {
        self.version = version
        self.id = id
        self.createdAt = createdAt
        self.roots = roots
        self.candidates = candidates
        self.skipped = skipped
        self.origin = origin
    }
}

extension Sequence<Int64> {
    /// Of sizes read from a file that anyone may have changed.
    public var cappedSum: Int64 {
        reduce(0) { sum, size in
            let (next, isTooLarge) = sum.addingReportingOverflow(Swift.max(size, 0))
            return isTooLarge ? .max : next
        }
    }
}
