import CryptoKit
import Darwin
import Foundation

/// The copy that stays, and the ones that go because of it.
public struct DuplicateChoice: Sendable, Equatable {
    public var keep: FoundFile
    public var remove: [FoundFile]
}

/// Two or more files with the same content.
public struct DuplicateGroup: Sendable, Equatable, Identifiable {
    /// The first is the suggestion of which one stays.
    public var files: [FoundFile]
    public let id: String

    init(_ files: [FoundFile]) {
        func siblings(_ file: FoundFile) -> Int { files.count { $0.sharesStorage(with: file) } }
        let ranked = files.map { (file: $0, siblings: siblings($0)) }.sorted { one, other in
            // Keeping the one with most clones moves the fewest files.
            if one.siblings != other.siblings { return one.siblings > other.siblings }
            if one.file.modified != other.file.modified { return one.file.modified < other.file.modified }
            return one.file.path < other.file.path
        }
        self.files = ranked.map(\.file)
        id = ranked.first?.file.path ?? ""
    }

    /// Every copy already occupies the same space: removing them frees nothing.
    public var isAlreadyShared: Bool {
        files.allSatisfy { $0.sharesStorage(with: files[0]) }
    }

    /// What goes when `keep` stays. Its clones stay too, since they take no space.
    public func choice(keeping keep: FoundFile) -> DuplicateChoice {
        DuplicateChoice(keep: keep, remove: files.filter { !$0.sharesStorage(with: keep) })
    }

    /// At most what removing the other copies frees.
    public func freed(keeping keep: FoundFile) -> Int64 {
        FoundFile.space(of: choice(keeping: keep).remove)
    }
}

public struct DuplicateScanResult: Sendable, Equatable {
    /// The ones that free most first.
    public var groups: [DuplicateGroup]
    public var filesRead: Int
    public var unreadable: [String]
    public var refusedRoots: [Refusal]
    /// Files left out because they could not be read, or changed meanwhile.
    public var skipped: Int
}

/// Looks for files with the same content. Read only: this type cannot remove anything.
public struct DuplicateFinder: Sendable {
    public enum Failure: Error, Sendable, Equatable, LocalizedError {
        case cannotCheck(path: String, reason: String)

        public var errorDescription: String? {
            switch self {
            case .cannotCheck(let path, let reason): "Não dá para verificar \(path): \(reason)."
            }
        }
    }

    public static let minimumSize: Int64 = 1_000_000

    private let scanner: FileScanner

    /// `config.fileRoots` and `config.protectedPaths` must be absolute.
    public init(
        config: Config, minimumSize: Int64 = Self.minimumSize,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        scanner = FileScanner(config: config, minimumSize: minimumSize, home: home)
    }

    /// Throws `CancellationError` when the task is cancelled.
    public func scan(progress: (@Sendable (String) -> Void)? = nil) async throws -> DuplicateScanResult {
        try Remover.withoutDownloads {
            let found = try scanner.walk(progress: progress)
            var reading = Reading(progress: progress)
            let groups = try groups(of: found.files, &reading)
            return DuplicateScanResult(
                groups: groups, filesRead: found.filesRead, unreadable: found.unreadable,
                refusedRoots: found.refusedRoots, skipped: reading.skipped)
        }
    }

    /// The copies of one file, of any size, in the chosen folders. The file itself may
    /// be outside them. No group in the result means no copy.
    public func copies(
        of url: URL, progress: (@Sendable (String) -> Void)? = nil
    ) async throws -> DuplicateScanResult {
        try Remover.withoutDownloads {
            let target = try describe(url)
            let everySize = FileScanner(config: scanner.config, minimumSize: 0, home: scanner.home)
            let found = try everySize.walk(length: target.length, progress: progress)
            var reading = Reading(progress: progress)
            var copies = found.files.filter { $0.path != target.path }
            // The target is read apart: when it fails, "no copies" would be a lie.
            for (title, key) in Self.steps where !copies.isEmpty {
                let expected = try key(target)
                copies = try reading.keys(of: copies, title, by: key).filter { $0.key == expected }.map(\.file)
            }
            return DuplicateScanResult(
                groups: copies.isEmpty ? [] : [DuplicateGroup([target] + copies)], filesRead: found.filesRead,
                unreadable: found.unreadable, refusedRoots: found.refusedRoots, skipped: reading.skipped)
        }
    }

    private func describe(_ url: URL) throws -> FoundFile {
        let components = SafetyFS.canonical(SafetyFS.split(url.path))
        let path = SafetyFS.join(components)
        func failure(_ reason: String) -> Failure { .cannotCheck(path: url.path, reason: reason) }

        let exclusions = FileExclusions(protectedPaths: scanner.config.protectedPaths, home: scanner.home)
        if let reason = exclusions.reason(downTo: Array(components.dropLast())) { throw failure(reason) }
        guard let entry = AttributeReader.attributes(of: path),
            let file = FileScanner.describe(components, entry: entry, exclusions: exclusions)
        else { throw failure("não é um arquivo comum, está oculto, protegido ou só no iCloud") }
        guard file.length > 0 else { throw failure("está vazio") }
        return file
    }

    /// A glance at the ends of each file spares reading most of them whole.
    private static let steps: [(title: String, key: @Sendable (FoundFile) throws -> SHA256.Digest)] = [
        ("Comparando", { try FileContent.sample(of: $0) }), ("Lendo", { try FileContent.digest(of: $0) }),
    ]

    private struct Reading {
        let progress: (@Sendable (String) -> Void)?
        var skipped = 0

        /// Leaves out, and counts, what cannot be read.
        mutating func keys(
            of files: [FoundFile], _ title: String, by key: (FoundFile) throws -> SHA256.Digest
        ) throws -> [(file: FoundFile, key: SHA256.Digest)] {
            var keys: [(file: FoundFile, key: SHA256.Digest)] = []
            for (index, file) in files.enumerated() {
                try Task.checkCancellation()
                progress?("\(title) \(index + 1)/\(files.count): \(file.path)")
                do {
                    keys.append((file, try key(file)))
                } catch is FileContent.Failure {
                    skipped += 1
                }
            }
            return keys
        }
    }

    private func groups(of files: [FoundFile], _ reading: inout Reading) throws -> [DuplicateGroup] {
        struct Key: Hashable {
            var length: Int64
            var digest: SHA256.Digest?
        }
        func pairs(_ sets: [Key: [FoundFile]]) -> [FoundFile] { sets.values.filter { $0.count > 1 }.flatMap { $0 } }

        var sets = Dictionary(grouping: files.filter { $0.length > 0 }) { Key(length: $0.length) }
        for (title, key) in Self.steps {
            let keys = try reading.keys(of: pairs(sets), title, by: key)
            sets = Dictionary(grouping: keys) { Key(length: $0.file.length, digest: $0.key) }
                .mapValues { $0.map(\.file) }
        }
        return sets.values.filter { $0.count > 1 }.map(DuplicateGroup.init)
            .map { (group: $0, freed: $0.freed(keeping: $0.files[0])) }
            .sorted { $0.freed != $1.freed ? $0.freed > $1.freed : $0.group.id < $1.group.id }
            .map(\.group)
    }
}
