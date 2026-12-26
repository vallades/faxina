import Foundation

/// Something that went to an external disk, or started to.
public struct ArchiveRecord: Codable, Sendable, Equatable, Identifiable {
    /// The one in the manifest.
    public var id: String
    /// Where the original was.
    public var source: String
    /// Of the disk where it was.
    public var sourceDiskUUID: String?
    public var name: String
    /// Below the root of the disk, which is not always mounted at the same place.
    public var folder: String
    public var diskUUID: String?
    public var diskName: String
    public var isFolder: Bool
    public var files: Int
    public var size: Int64
    public var startedAt: Date
    /// `nil` for a copy that did not end.
    public var finishedAt: Date?
    public var manifestSHA256: String?
    /// The disk does not keep everything.
    public var isIncomplete = false
    /// The last time everything on the disk matched the manifest.
    public var checkedAt: Date?
    /// What to say of it, when the last time it was looked at was not good.
    public var problem: String?
    public var removedAt: Date?

    /// Of a copy about to start.
    public init(id: String, review: ArchiveReview, startedAt: Date = Date()) {
        self.id = id
        let request = review.request
        source = request.source
        sourceDiskUUID = review.sourceDiskUUID
        name = request.name
        let mount = SafetyFS.split(review.volume.path)
        let whole = SafetyFS.split(request.folder)
        folder = whole.dropFirst(whole.starts(with: mount) ? mount.count : 0).joined(separator: "/")
        diskUUID = review.volume.uuid
        diskName = review.volume.name
        isFolder = review.isFolder
        files = review.files
        size = review.size
        self.startedAt = startedAt
    }

    public mutating func finish(_ copy: ArchiveCopy) {
        finishedAt = copy.finishedAt
        checkedAt = copy.finishedAt
        manifestSHA256 = copy.manifestSHA256
        isIncomplete = copy.isIncomplete
        problem = nil
    }
}

public enum ArchiveStoreError: Error, Equatable, Sendable, LocalizedError {
    case refused(path: String, detail: String)

    public var errorDescription: String? {
        switch self {
        case .refused(let path, let detail):
            "A lista de arquivados não pôde ser lida ou gravada, porque há um problema com \(path): \(detail)"
        }
    }
}

/// The list of what was archived. It is only a help to find things: what is on each disk
/// is said by the manifest there.
public struct ArchiveStore: Sendable {
    public let fileURL: URL

    private struct Document: Codable {
        var version = 1
        var archives: [ArchiveRecord]
    }

    /// Defaults to `~/.faxina/archives.json`.
    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".faxina/archives.json")
    }

    /// The newest first. Empty when there is no file.
    public func load() throws -> [ArchiveRecord] {
        do {
            guard let data = try file.load() else { return [] }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let document = try decoder.decode(Document.self, from: data)
            guard document.version == 1 else { throw OwnFile.Problem(detail: "foi gravado por outra versão da Faxina") }
            return document.archives.sorted { $0.startedAt > $1.startedAt }
        } catch {
            throw refusal(error)
        }
    }

    /// Adds it, or takes the place of the one with the same id.
    public func save(_ record: ArchiveRecord) throws { try change(record.id, to: record) }

    /// Only from the list: nothing changes on the disk.
    public func forget(_ id: String) throws { try change(id, to: nil) }

    private func change(_ id: String, to record: ArchiveRecord?) throws {
        // Throws when it cannot be read, so that it is never replaced by a shorter one.
        let all = try load().filter { $0.id != id } + (record.map { [$0] } ?? [])
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            encoder.dateEncodingStrategy = .iso8601
            try file.save(try encoder.encode(Document(archives: all)))
        } catch {
            throw refusal(error)
        }
    }

    private var file: OwnFile { OwnFile(url: fileURL, largest: 8 << 20) }

    private func refusal(_ error: any Error) -> ArchiveStoreError {
        let problem = error is DecodingError ? OwnFile.unknown : error as? OwnFile.Problem
        return .refused(path: fileURL.path, detail: problem?.detail ?? SystemMessage.describe(error))
    }
}
