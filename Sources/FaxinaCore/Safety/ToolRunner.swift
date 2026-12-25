import Foundation

struct ToolError: Error, Equatable, LocalizedError {
    /// In Portuguese.
    var message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

/// Runs the few programs of other people that Faxina calls, without a shell and with
/// an environment made from nothing: what is set in the user's shell does not count.
struct ToolRunner: Sendable {
    let home: URL
    /// Folders where a program may be, in order.
    let folders: [String]
    /// Limits for a question, a simulation and the command itself.
    var questionTimeout: TimeInterval = 30
    var simulationTimeout: TimeInterval = 180
    var commandTimeout: TimeInterval = 1800

    /// Where the installers of these tools put them.
    static func standardFolders(home: URL) -> [String] {
        ["/opt/homebrew/bin", "/usr/local/bin", home.path + "/.local/bin", home.path + "/Library/pnpm"]
    }

    /// The first one found that nobody else could have changed. Throws when there is one
    /// and it cannot be trusted; `nil` when there is none.
    func program(_ name: String) throws -> String? {
        for folder in folders {
            let path = folder + "/" + name
            guard case .success = SafetyFS.lstat(path) else { continue }
            guard access(path, X_OK) == 0 else { continue }
            if let weak = Self.changeableByOthers(path) {
                throw ToolError("outra pessoa deste Mac pode alterar \(weak), então o programa não é usado")
            }
            return path
        }
        return nil
    }

    /// The first item on the way to the program, links included, that belongs to someone
    /// else or that someone else may write to. Administrators do not count: they can
    /// change anything.
    static func changeableByOthers(_ path: String) -> String? {
        var pending = [SafetyFS.split(path)]
        var followed = 0
        while let components = pending.popLast() {
            var walked: [String] = []
            for (index, name) in components.enumerated() {
                if name == ".." {
                    _ = walked.popLast()
                    continue
                }
                walked.append(name)
                let current = SafetyFS.join(walked)
                var info = stat()
                guard lstat(current, &info) == 0, info.st_uid == 0 || info.st_uid == getuid() else { return current }
                if info.st_mode & S_IFMT == S_IFLNK {
                    followed += 1
                    guard followed <= 32, let target = try? FileManager.default.destinationOfSymbolicLink(atPath: current)
                    else { return current }
                    let base = target.hasPrefix("/") ? [] : Array(walked.dropLast())
                    pending.append(base + SafetyFS.split(target) + components.dropFirst(index + 1))
                    break
                }
                let administrators: Set<gid_t> = [0, 80]
                if info.st_mode & S_IWOTH != 0 || (info.st_mode & S_IWGRP != 0 && !administrators.contains(info.st_gid)) {
                    return current
                }
            }
        }
        return nil
    }

    enum Limit { case question, simulation, command }

    /// - Parameter network: when false, downloads are sent to a port where nobody answers.
    func run(
        _ program: String, _ arguments: [String], in directory: String, limit: Limit,
        network: Bool = false, extra: [String: String] = [:]
    ) throws -> ProcessRunner.Output {
        let own = ProcessInfo.processInfo.environment
        var environment = [
            "HOME": home.path,
            // A script finds its interpreter beside it.
            "PATH": (program as NSString).deletingLastPathComponent + ":/usr/bin:/bin:/usr/sbin:/sbin",
            "LC_ALL": "en_US.UTF-8", "NO_COLOR": "1", "TERM": "dumb",
        ]
        for key in ["USER", "LOGNAME", "TMPDIR"] { environment[key] = own[key] }
        if network {
            environment["SSH_AUTH_SOCK"] = own["SSH_AUTH_SOCK"]
        } else {
            for key in ["http_proxy", "https_proxy", "HTTPS_PROXY", "ALL_PROXY", "all_proxy"] {
                environment[key] = "http://127.0.0.1:9"
            }
        }
        environment.merge(extra) { $1 }

        let timeout =
            switch limit {
            case .question: questionTimeout
            case .simulation: simulationTimeout
            case .command: commandTimeout
            }
        let name = (program as NSString).lastPathComponent
        do {
            return try ProcessRunner.run(
                executableURL: URL(fileURLWithPath: program), arguments: arguments, environment: environment,
                directory: URL(fileURLWithPath: directory, isDirectory: true), timeout: timeout,
                // Time to put away what it has in hand.
                grace: limit == .command ? 5 : 0)
        } catch ProcessRunner.Failure.timedOut {
            throw ToolError("o \(name) não terminou em \(Int(timeout.rounded(.up))) s e foi interrompido")
        } catch ProcessRunner.Failure.unreadable(let code) {
            throw ToolError("não foi possível ler a resposta do \(name): \(SystemMessage.describe(errno: code))")
        } catch ProcessRunner.Failure.signalled {
            throw ToolError("o \(name) foi encerrado por um sinal")
        } catch {
            throw ToolError("não foi possível executar o \(name): \(SystemMessage.describe(error))")
        }
    }
}
