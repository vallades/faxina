import Foundation

public struct HistoryEntry: Codable, Sendable, Equatable {
    public enum Outcome: String, Codable, Sendable {
        /// Written before acting; alone, it means the action was interrupted.
        case started
        case deleted, trashed, failed
        /// Failed after removing part of the content.
        case partial
    }

    public var date: Date
    public var operationID: String
    public var planID: String
    public var ruleID: String
    public var path: String
    public var action: ActionKind
    public var size: Int64
    public var outcome: Outcome
    public var trashPath: String?
    public var detail: String?

    public init(
        date: Date, operationID: String, planID: String, ruleID: String, path: String,
        action: ActionKind, size: Int64, outcome: Outcome, trashPath: String? = nil, detail: String? = nil
    ) {
        self.date = date
        self.operationID = operationID
        self.planID = planID
        self.ruleID = ruleID
        self.path = path
        self.action = action
        self.size = size
        self.outcome = outcome
        self.trashPath = trashPath
        self.detail = detail
    }
}

public struct HistoryStore: Sendable {
    public let fileURL: URL

    /// Defaults to `~/.faxina/history.jsonl`.
    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".faxina/history.jsonl")
    }

    public func append(_ entry: HistoryEntry) throws {
        fatalError("stub")
    }

    /// Oldest first.
    public func entries() throws -> [HistoryEntry] {
        fatalError("stub")
    }
}
