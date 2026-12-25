import Foundation

public struct Installer: Sendable, Equatable, Identifiable {
    public var file: FoundFile
    /// Name of an installed app that seems to be the one it installs. Only the names
    /// are compared, so this is never a certainty.
    public var installedApp: String?

    public var id: String { file.path }

    public init(file: FoundFile, installedApp: String?) {
        self.file = file
        self.installedApp = installedApp
    }
}

/// Looks for installers that arrived in Downloads over a month ago and that nobody touched since. Read only: this
/// type cannot remove anything.
struct InstallerScanner: Sendable {
    static let minimumAge: TimeInterval = 30 * 24 * 3600

    let config: Config
    let home: URL
    let applications: [URL]
    var minimumSize: Int64 = 1_000_000

    struct Result: Sendable, Equatable {
        var installers: [Installer] = []
        var skipped: [Skipped] = []
    }

    static func isInstaller(_ path: String) -> Bool {
        ["dmg", "pkg"].contains((path as NSString).pathExtension.lowercased())
    }

    /// The same configuration, for looking only in Downloads.
    static func scope(_ config: Config, home: URL) throws -> Config {
        try config.lookingForFiles(in: folder(home), home: home)
    }

    private static func folder(_ home: URL) -> URL { home.appendingPathComponent("Downloads", isDirectory: true) }

    /// Throws `CancellationError` when the task is cancelled.
    func scan() throws -> Result {
        var result = Result()
        let folder = Self.folder(home).path
        if case .failure(let error) = SafetyFS.stat(folder), error.isMissing { return result }
        let scope: Config
        do {
            scope = try Self.scope(config, home: home)
        } catch {
            result.skipped.append(Skipped(path: folder, reason: "é um link para um lugar que a Faxina não mexe", unread: true))
            return result
        }
        let found = try Remover.withoutDownloads {
            try FileScanner(config: scope, minimumSize: minimumSize, home: home).walk(progress: nil)
        }
        result.skipped =
            found.refusedRoots.map { Skipped(path: $0.path, reason: $0.reason, unread: true) }
            + found.unreadable.map { Skipped(path: $0, reason: "não foi possível ler a pasta", unread: true) }
        let old = Date(timeIntervalSinceNow: -Self.minimumAge)
        let files = found.files.filter { file in
            // A copy may keep an old date, so the day it arrived counts too.
            Self.isInstaller(file.path) && file.lastActivity < old && Self.added(file.path).map { $0 < old } == true
        }
        guard !files.isEmpty else { return result }
        let apps = InstalledApp.all(
            in: applications, FileExclusions(protectedPaths: config.protectedPaths, home: home)
        ).map(\.name)
        result.installers = files.map { file in
            Installer(file: file, installedApp: Self.app(of: (file.path as NSString).lastPathComponent, in: apps))
        }
        return result
    }

    /// When it was put in its folder.
    private static func added(_ path: String) -> Date? {
        try? URL(fileURLWithPath: path).resourceValues(forKeys: [.addedToDirectoryDateKey]).addedToDirectoryDate
    }

    /// Words that an installer adds to the name of its app.
    private static let extras: Set<String> = [
        "mac", "macos", "osx", "os", "x", "darwin", "intel", "apple", "silicon", "arm", "arm64", "aarch64", "x64", "x86", "amd64",
        "universal", "installer", "install", "setup", "latest", "stable", "release", "v", "version", "build", "dmg", "pkg",
    ]

    /// The installed app whose name starts the name of the file, when the rest is only
    /// a version, a platform or the like: `Firefox Nightly.dmg` is not `Firefox`.
    static func app(of fileName: String, in apps: [String]) -> String? {
        let file = words((fileName as NSString).deletingPathExtension)
        return apps.filter { app in
            let name = words(app).joined()
            guard name.count > 2 else { return false }
            return file.indices.contains { index in
                file[...index].joined() == name
                    && file[(index + 1)...].allSatisfy { $0.allSatisfy(\.isNumber) || extras.contains($0) }
            }
        }.max { $0.count != $1.count ? $0.count < $1.count : $0 > $1 }
    }

    /// Lowercase, without accents, split at anything that is not a letter or a digit.
    private static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
}
