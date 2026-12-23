import Foundation

public enum RemoverError: Error, Equatable, Sendable, LocalizedError {
    /// The folder (or something in it) is not what the scan saw.
    case changed(String)
    case symbolicLink(String)
    case mountedVolume(String)
    /// `partial`: some of the content was already removed.
    case failed(path: String, detail: String, partial: Bool)

    public var errorDescription: String? {
        switch self {
        case .changed(let path): "Mudou desde o scan: \(path)"
        case .symbolicLink(let path): "O caminho passa por um link simbólico: \(path)"
        case .mountedVolume(let path): "Há um volume montado dentro: \(path)"
        case .failed(let path, let detail, _): "Falha em \(path): \(detail)"
        }
    }
}

public struct Remover: Sendable {
    /// Returns where the item ended up, when known. Must throw rather than delete.
    public typealias Trash = @Sendable (URL) throws -> URL?

    public static let systemTrash: Trash = { url in
        fatalError("stub")
    }

    private let trash: Trash

    public init(trash: @escaping Trash = Remover.systemTrash) {
        self.trash = trash
    }

    /// Read only. Walks without following links and throws if a volume is mounted
    /// inside, if anything changed after `changedAfter`, or if something cannot be read.
    public func inspect(_ path: String, expecting: FileIdentity, changedAfter: Date) throws {
        fatalError("stub")
    }

    /// Removes permanently, after checking the identity again.
    public func delete(_ path: String, expecting: FileIdentity) throws {
        fatalError("stub")
    }

    /// Moves to the Trash, after checking the identity again.
    public func moveToTrash(_ path: String, expecting: FileIdentity) throws -> URL? {
        fatalError("stub")
    }
}
