import Foundation
import Testing

@testable import FaxinaCore

/// A fake home folder with a fake Trash beside it. The real ones are never read
/// nor touched.
struct FileSandbox {
    let base: String
    let history: HistoryStore

    init() throws {
        let url = TestDirectory.base.appendingPathComponent("faxina-files-\(UUID().uuidString).noindex", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        base = try #require(SafetyFS.realPath(url.path))
        history = HistoryStore(fileURL: URL(fileURLWithPath: base + "/history.jsonl"))
        for folder in ["home/Docs", "trash"] { try self.folder(folder) }
    }

    func remove() { try? FileManager.default.removeItem(atPath: base) }
    func path(_ relative: String) -> String { base + "/" + relative }
    func exists(_ relative: String) -> Bool { FileManager.default.fileExists(atPath: path(relative)) }
    var home: URL { URL(fileURLWithPath: path("home"), isDirectory: true) }

    func folder(_ relative: String) throws {
        try FileManager.default.createDirectory(atPath: path(relative), withIntermediateDirectories: true)
    }

    @discardableResult
    func file(_ relative: String, kilobytes: Int = 100, byte: UInt8 = 7) throws -> String {
        try folder((relative as NSString).deletingLastPathComponent)
        try Data(repeating: byte, count: kilobytes * 1024).write(to: URL(fileURLWithPath: path(relative)))
        return path(relative)
    }

    func config(_ roots: [String] = ["home/Docs"], protected: [String] = []) -> Config {
        Config(
            roots: [], protectedPaths: protected.map(path), idleDays: 30, rules: [], fileRoots: roots.map(path))
    }

    func scan(_ roots: [String] = ["home/Docs"], protected: [String] = []) async throws -> FileScanResult {
        try await FileScanner(
            config: config(roots, protected: protected), minimumSize: 50_000, home: home
        ).scan()
    }

    /// Paths found, relative to the sandbox.
    func found(_ roots: [String] = ["home/Docs"], protected: [String] = []) async throws -> [String] {
        try await scan(roots, protected: protected).files.map { String($0.path.dropFirst(base.count + 1)) }.sorted()
    }

    func trasher(
        _ roots: [String] = ["home/Docs"], protected: [String] = [], beforeMoving: @escaping @Sendable (URL) throws -> Void = { _ in },
        didCompare: @escaping @Sendable () -> Void = {}, willMove: @escaping @Sendable () -> Void = {}
    ) -> FileTrasher {
        let trash = path("trash")
        return FileTrasher(
            config: config(roots, protected: protected), history: history,
            trash: { url in
                try beforeMoving(url)
                let destination = URL(fileURLWithPath: trash + "/" + UUID().uuidString)
                try FileManager.default.moveItem(at: url, to: destination)
                return destination
            }, inUse: InUseGuard(), home: home, didCompare: didCompare, willMove: willMove)
    }
}
