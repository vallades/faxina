import Foundation

public enum AlertStoreError: Error, Equatable, Sendable, LocalizedError {
    case refused(path: String, detail: String)

    public var errorDescription: String? {
        switch self {
        case .refused(let path, let detail):
            return "Os alertas dispensados não ficam guardados desta vez, porque há um problema com \(path): \(detail)"
        }
    }
}

/// Which alerts are open and which were dismissed, so that closing Faxina does not bring
/// them back. Kinds, dates and the free space: no name of an app, a file or a folder.
public struct AlertStore: Sendable {
    public let fileURL: URL

    private struct Document: Codable {
        var version = 1
        var alerts: [String: ActiveAlert]
        var told: [String: Date]?
    }

    /// Defaults to `~/.faxina/alerts.json`.
    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".faxina/alerts.json")
    }

    /// Empty when there is no file. Anything that is not a file written here throws.
    public func load() throws -> AlertBook {
        do {
            guard let data = try file.load() else { return AlertBook() }
            let document = try JSONDecoder().decode(Document.self, from: data)
            let other = OwnFile.Problem(detail: "foi gravado por outra versão da Faxina")
            guard document.version == 1 else { throw other }
            func known<Value>(_ values: [String: Value]) throws -> [AlertKind: Value] {
                var result: [AlertKind: Value] = [:]
                for (name, value) in values {
                    guard let kind = AlertKind(rawValue: name) else { throw other }
                    result[kind] = value
                }
                return result
            }
            return AlertBook(alerts: try known(document.alerts), told: try known(document.told ?? [:]))
        } catch {
            throw refusal(error)
        }
    }

    /// Replaces the whole file at once. Whoever could not read it must not call this.
    public func save(_ book: AlertBook) throws {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let alerts = Dictionary(uniqueKeysWithValues: book.alerts.map { ($0.key.rawValue, $0.value) })
            let told = Dictionary(uniqueKeysWithValues: book.told.map { ($0.key.rawValue, $0.value) })
            try file.save(try encoder.encode(Document(alerts: alerts, told: told)))
        } catch {
            throw refusal(error)
        }
    }

    private var file: OwnFile { OwnFile(url: fileURL, largest: 64 * 1024) }

    private func refusal(_ error: any Error) -> AlertStoreError {
        let problem = error is DecodingError ? OwnFile.unknown : error as? OwnFile.Problem
        return .refused(path: fileURL.path, detail: problem?.detail ?? SystemMessage.describe(error))
    }
}
