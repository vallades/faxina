import Foundation

/// Which plan of an assistant waits for the person, in `~/.faxina/suggestion.json`: only its
/// identifier, and only the last one.
public struct SuggestionStore: Sendable {
    private struct Waiting: Codable { var plan: String? }

    private let file: OwnFile

    public init(fileURL: URL? = nil) {
        let url = fileURL
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".faxina/suggestion.json")
        file = OwnFile(url: url, largest: 10_000)
    }

    /// It may be anything: ask `PlanStore.load(id:)` for the plan.
    public func current() throws -> String? {
        try told {
            guard let data = try file.load() else { return nil }
            guard let waiting = try? JSONDecoder().decode(Waiting.self, from: data) else { throw OwnFile.unknown }
            return waiting.plan
        }
    }

    public func offer(_ id: String) throws {
        try told { try file.save(try JSONEncoder().encode(Waiting(plan: id))) }
    }

    /// Another one that came meanwhile stays.
    public func dismiss(_ id: String) throws {
        guard try current() == id else { return }
        try told { try file.save(try JSONEncoder().encode(Waiting(plan: nil))) }
    }

    private func told<Value>(_ work: () throws -> Value) throws -> Value {
        do {
            return try work()
        } catch {
            throw AssistantStoreError.unavailable(
                path: file.url.path, detail: (error as? OwnFile.Problem)?.detail ?? SystemMessage.describe(error))
        }
    }
}
