import Foundation

/// Talks to `launchctl` about the agents of the person who is logged in, and no others.
public struct LaunchControl: Sendable {
    /// Takes an agent out of what is running, if what is loaded with that label came from
    /// that file, and says whether there was something to take out.
    public var stop: @Sendable (_ label: String, _ file: String) throws -> Bool
    /// Loads the agent that a file describes. One that is loaded stays as it is.
    public var start: @Sendable (_ label: String, _ file: String) throws -> Void

    public init(
        stop: @escaping @Sendable (String, String) throws -> Bool, start: @escaping @Sendable (String, String) throws -> Void
    ) {
        self.stop = stop
        self.start = start
    }

    public struct Failure: Error, LocalizedError, Equatable {
        public var errorDescription: String?
        init(_ text: String) { errorDescription = text }
        init(status: Int32) { errorDescription = "o macOS não aceitou o pedido sobre o agente (código \(status))" }
    }

    public static let system: LaunchControl = {
        let domain = "gui/\(getuid())"
        @Sendable func ask(_ arguments: [String], accepting: Set<Int32> = [0]) throws -> ProcessRunner.Output {
            let answer = try ProcessRunner.run(
                executableURL: URL(fileURLWithPath: "/bin/launchctl"), arguments: arguments,
                environment: ["PATH": "/usr/bin:/bin"], directory: URL(fileURLWithPath: "/"), timeout: 20)
            guard accepting.contains(answer.status) else { throw Failure(status: answer.status) }
            return answer
        }
        /// The file that what is loaded came from, or `nil` when nothing is.
        @Sendable func source(_ label: String) throws -> String? {
            // 113: there is no such agent now.
            let answer = try ask(["print", domain + "/" + label], accepting: [0, 113])
            guard answer.status == 0 else { return nil }
            guard let path = file(inAnswer: String(decoding: answer.stdout, as: UTF8.self)) else {
                throw Failure("o macOS não disse de onde veio o que está rodando com esse nome")
            }
            return path
        }
        return LaunchControl(
            stop: { label, file in
                guard let loaded = try source(label) else { return false }
                guard isSame(loaded, file) else { throw Failure("outro programa usa o mesmo nome") }
                // 36: it is ending. 3 and 113: it ended by itself.
                _ = try ask(["bootout", domain + "/" + label], accepting: [0, 3, 36, 113])
                let limit = ContinuousClock.now + .seconds(10)
                while try source(label) != nil {
                    guard ContinuousClock.now < limit else { throw Failure("o agente demorou demais para parar") }
                    Thread.sleep(forTimeInterval: 0.1)
                }
                return true
            },
            start: { label, file in
                if try source(label) == nil { _ = try ask(["bootstrap", domain, file]) }
            })
    }()

    /// From `launchctl print`: the first `path = ` of the agent itself.
    static func file(inAnswer text: String) -> String? {
        for line in text.split(separator: "\n") {
            guard line.hasPrefix("\tpath = ") else { continue }
            let path = String(line.dropFirst(8))
            return path.hasPrefix("/") ? path : nil
        }
        return nil
    }

    static func isSame(_ a: String, _ b: String) -> Bool {
        SafetyFS.folded(SafetyFS.canonical(SafetyFS.split(a))) == SafetyFS.folded(SafetyFS.canonical(SafetyFS.split(b)))
    }

    /// Labels that Faxina never acts on: Apple's, and whatever comes with macOS.
    static func isOfTheSystem(_ label: String) -> Bool {
        label.lowercased().hasPrefix("com.apple.")
            || ["LaunchAgents", "LaunchDaemons"].contains { access("/System/Library/\($0)/\(label).plist", F_OK) == 0 }
    }

    /// `nil` unless it is a small regular file with a dictionary.
    static func read(_ path: String) -> [String: Any]? {
        var info = Darwin.stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size < 1_000_000,
            let data = FileManager.default.contents(atPath: path)
        else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }

    /// What an agent or a daemon runs, as its file says.
    struct Job: Equatable {
        var label: String
        /// Absolute path.
        var program: String

        /// `nil` when the file says neither, or not in a way that can be trusted.
        init?(contentsOf path: String) {
            guard let plist = LaunchControl.read(path),
                let label = plist["Label"] as? String, Self.isLabel(label),
                let program = plist["Program"] as? String ?? (plist["ProgramArguments"] as? [String])?.first,
                program.hasPrefix("/"), !program.utf8.contains(0), !SafetyFS.split(program).contains("..")
            else { return nil }
            self.label = label
            self.program = program
        }

        /// It becomes part of an argument, so nothing that could mean something else.
        static func isLabel(_ text: String) -> Bool {
            !text.isEmpty && text.utf8.count < 256
                && text.unicodeScalars.allSatisfy { $0.value > 0x20 && $0.value != 0x7F && $0 != "/" }
        }

        func isInside(_ folder: String) -> Bool {
            let folders = [SafetyFS.split(folder), SafetyFS.canonical(SafetyFS.split(folder))].map(SafetyFS.folded)
            let programs = [SafetyFS.split(program), SafetyFS.canonical(SafetyFS.split(program))].map(SafetyFS.folded)
            return folders.contains { folder in programs.contains { $0.count > folder.count && $0.starts(with: folder) } }
        }
    }
}
