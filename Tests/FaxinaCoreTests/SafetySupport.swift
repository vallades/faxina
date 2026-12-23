import Foundation

/// A throwaway folder, removed when the test process ends. (Removing it in a
/// `deinit` would race the test: ARC may release the value after its last use.)
final class SafetySandbox {
    /// Deliberately left unresolved: on macOS it goes through `/var`, a link.
    let url: URL

    private static let base: URL = {
        atexit { SafetySandbox.removeAll() }
        return FileManager.default.temporaryDirectory
            .appendingPathComponent("faxina-safety-\(getpid())")
    }()

    init() throws {
        url = Self.base.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    private static func removeAll() {
        // Give back permissions a test may have taken away.
        if let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) {
            for case let item as URL in walker {
                var info = stat()
                if lstat(item.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR {
                    chmod(item.path, 0o755)
                }
            }
        }
        try? FileManager.default.removeItem(at: base)
    }

    func path(_ relative: String) -> URL {
        url.appendingPathComponent(relative)
    }

    @discardableResult
    func directory(_ relative: String) throws -> URL {
        let target = path(relative)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        return target
    }

    @discardableResult
    func file(_ relative: String, _ contents: String = "x") throws -> URL {
        let target = path(relative)
        try FileManager.default.createDirectory(
            at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: target)
        return target
    }

    @discardableResult
    func link(_ relative: String, to destination: URL) throws -> URL {
        let target = path(relative)
        try FileManager.default.createSymbolicLink(at: target, withDestinationURL: destination)
        return target
    }

    struct GitFailure: Error { var message: String }

    func git(_ arguments: [String], in relative: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = [
            "-C", path(relative).path,
            "-c", "user.name=test", "-c", "user.email=test@example.invalid",
            "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null",
            "-c", "protocol.file.allow=always",
        ] + arguments
        process.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        let errors = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        try process.run()
        let data = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw GitFailure(message: "git \(arguments): \(String(decoding: data, as: UTF8.self))")
        }
    }

    /// A repository isolated from the user's global ignore file.
    @discardableResult
    func repository(_ relative: String, ignore: String? = nil) throws -> URL {
        let target = try directory(relative)
        try git(["init", "-q"], in: relative)
        try git(["config", "core.excludesFile", "/dev/null"], in: relative)
        if let ignore { try file(relative + "/.gitignore", ignore) }
        return target
    }

    func commitAll(_ relative: String) throws {
        try git(["add", "-A"], in: relative)
        try git(["commit", "-q", "--allow-empty", "-m", "test"], in: relative)
    }
}
