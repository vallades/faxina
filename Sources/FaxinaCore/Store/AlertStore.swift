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
        guard try check() else { return AlertBook() }
        // Not blocked by a pipe, nor taken elsewhere by a link put there after the check.
        let file = open(fileURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { throw refusal(SystemMessage.describe(errno: errno)) }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        do {
            let data = try handle.read(upToCount: Self.largest + 1) ?? Data()
            guard data.count <= Self.largest else { throw refusal("o conteúdo não é o que a Faxina grava") }
            let document = try JSONDecoder().decode(Document.self, from: data)
            guard document.version == 1 else { throw refusal("foi gravado por outra versão da Faxina") }
            func known<Value>(_ values: [String: Value]) throws -> [AlertKind: Value] {
                var result: [AlertKind: Value] = [:]
                for (name, value) in values {
                    guard let kind = AlertKind(rawValue: name) else {
                        throw refusal("foi gravado por outra versão da Faxina")
                    }
                    result[kind] = value
                }
                return result
            }
            return AlertBook(alerts: try known(document.alerts), told: try known(document.told ?? [:]))
        } catch let error as AlertStoreError {
            throw error
        } catch is DecodingError {
            throw refusal("o conteúdo não é o que a Faxina grava")
        } catch {
            throw refusal(SystemMessage.describe(error))
        }
    }

    /// Replaces the whole file at once. Whoever could not read it must not call this.
    public func save(_ book: AlertBook) throws {
        _ = try check()
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let alerts = Dictionary(uniqueKeysWithValues: book.alerts.map { ($0.key.rawValue, $0.value) })
            let told = Dictionary(uniqueKeysWithValues: book.told.map { ($0.key.rawValue, $0.value) })
            let data = try encoder.encode(Document(alerts: alerts, told: told))
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            // Renamed over the name: whatever is there by then is replaced, never written through.
            try data.write(to: fileURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch {
            throw refusal(SystemMessage.describe(error))
        }
    }

    private static let largest = 64 * 1024

    private func refusal(_ detail: String) -> AlertStoreError { .refused(path: fileURL.path, detail: detail) }

    /// Whether there is a file. Throws when what is there is not a plain one.
    private func check() throws -> Bool {
        var info = stat()
        let folder = fileURL.deletingLastPathComponent().path
        if lstat(folder, &info) == 0, info.st_mode & S_IFMT != S_IFDIR {
            throw refusal("a pasta é um link simbólico ou não é uma pasta")
        }
        guard lstat(fileURL.path, &info) == 0 else {
            if errno == ENOENT { return false }
            throw refusal(SystemMessage.describe(errno: errno))
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
            throw refusal("não é um arquivo comum (link simbólico ou hard link)")
        }
        return true
    }
}
