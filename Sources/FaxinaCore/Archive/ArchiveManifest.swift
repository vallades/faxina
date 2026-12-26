import CryptoKit
import Darwin
import Foundation

/// What an archive holds, written beside it so that it can be checked years later,
/// with or without Faxina. It names nothing of the Mac it came from.
public struct ArchiveManifest: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case file, folder, link }

    public struct Item: Codable, Sendable, Equatable {
        /// Relative to the folder that holds the manifest, so it starts with the name
        /// of the archive.
        public var path: String
        public var kind: Kind
        public var size: Int64?
        /// Of the original, to the nanosecond.
        public var modified: String?
        /// Of the content. For a link, of where it points: that may be a path of the Mac.
        public var sha256: String?
        /// Of the resource fork, for the old files that have one.
        public var forkSHA256: String?
        /// `true` when the disk could not keep that part.
        public var isForkMissing: Bool?
        /// `true` when the disk could not keep it.
        public var isMissing: Bool?
    }

    public static let suffix = ".faxina.json"
    static let format = "faxina-arquivo"

    public var format: String
    public var version: Int
    public var id: String
    public var name: String
    public var createdAt: String
    public var items: [Item]

    init(id: String, name: String, createdAt: Date, items: [Item]) {
        format = Self.format
        version = 1
        self.id = id
        self.name = name
        self.createdAt = PlanDate.string(from: createdAt)
        self.items = items
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    static func text(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Always in UTC. Written this way because `Date` cannot hold nanoseconds.
    static func text(_ time: timespec) -> String {
        var seconds = time.tv_sec
        var parts = tm()
        gmtime_r(&seconds, &parts)
        return String(
            format: "%04d-%02d-%02dT%02d:%02d:%02d.%09dZ", Int(parts.tm_year) + 1900, parts.tm_mon + 1, parts.tm_mday,
            parts.tm_hour, parts.tm_min, parts.tm_sec, time.tv_nsec)
    }
}
