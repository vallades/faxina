import Foundation

public enum AssistantStoreError: Error, Equatable, Sendable, LocalizedError {
    case unavailable(path: String, detail: String)

    public var errorDescription: String? {
        switch self {
        case .unavailable(let path, let detail):
            "O que a Faxina guarda sobre assistentes não pôde ser lido ou gravado: há um problema com \(path): \(detail)"
        }
    }
}

/// Whether assistants may ask Faxina for plans, in `~/.faxina/assistants.json`. Apart from the
/// configuration, which says what may be cleaned and not who may ask. Off until turned on.
public struct AssistantStore: Sendable {
    private struct Choice: Codable { var enabled: Bool }

    private let file: OwnFile

    public init(fileURL: URL? = nil) {
        let url = fileURL
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".faxina/assistants.json")
        file = OwnFile(url: url, largest: 10_000)
    }

    /// Throws when there is something else in place of the file: whoever asks must take it as off.
    public func isEnabled() throws -> Bool {
        do {
            guard let data = try file.load() else { return false }
            guard let choice = try? JSONDecoder().decode(Choice.self, from: data) else { throw OwnFile.unknown }
            return choice.enabled
        } catch {
            throw problem(error)
        }
    }

    /// What was there is replaced, even if broken: it only holds this choice.
    public func setEnabled(_ enabled: Bool) throws {
        do {
            try file.save(try JSONEncoder().encode(Choice(enabled: enabled)))
        } catch {
            throw problem(error)
        }
    }

    private func problem(_ error: any Error) -> AssistantStoreError {
        .unavailable(
            path: file.url.path, detail: (error as? OwnFile.Problem)?.detail ?? SystemMessage.describe(error))
    }
}
