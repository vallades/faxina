import Foundation

/// Talks to `launchctl` about the agents of the person who is logged in, and no others.
public struct LaunchControl: Sendable {
    /// What macOS says now, by label.
    public struct State: Sendable, Equatable {
        /// What was turned on or off, whatever the file says.
        public var overrides: [String: Bool]
        public var loaded: Set<String>
        public var running: Set<String>

        public init(overrides: [String: Bool] = [:], loaded: Set<String> = [], running: Set<String> = []) {
            self.overrides = overrides
            self.loaded = loaded
            self.running = running
        }
    }

    /// Takes an agent out of what is running, if what is loaded with that label came from
    /// that file, and says whether there was something to take out.
    public var stop: @Sendable (_ label: String, _ file: String) throws -> Bool
    /// Loads the agent that a file describes. One that is loaded stays as it is.
    public var start: @Sendable (_ label: String, _ file: String) throws -> Void
    /// macOS keeps it, even after a restart. What is running goes on.
    public var setEnabled: @Sendable (_ label: String, _ isOn: Bool) throws -> Void
    /// The file that what is loaded with that label came from, or `nil` when nothing is.
    public var source: @Sendable (_ label: String) throws -> String?
    public var state: @Sendable () throws -> State

    public init(
        stop: @escaping @Sendable (String, String) throws -> Bool, start: @escaping @Sendable (String, String) throws -> Void,
        setEnabled: @escaping @Sendable (String, Bool) throws -> Void, source: @escaping @Sendable (String) throws -> String?,
        state: @escaping @Sendable () throws -> State
    ) {
        self.stop = stop
        self.start = start
        self.setEnabled = setEnabled
        self.source = source
        self.state = state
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
                environment: ["PATH": "/usr/bin:/bin"], directory: URL(fileURLWithPath: "/"), timeout: 40)
            guard accepting.contains(answer.status) else { throw Failure(status: answer.status) }
            return answer
        }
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
                // By default macOS waits 20 seconds before ending it by force.
                let limit = ContinuousClock.now + .seconds(25)
                while try source(label) != nil {
                    guard ContinuousClock.now < limit else { throw Failure("o agente demorou demais para parar") }
                    Thread.sleep(forTimeInterval: 0.1)
                }
                return true
            },
            start: { label, file in
                if try source(label) == nil { _ = try ask(["bootstrap", domain, file]) }
            },
            setEnabled: { label, isOn in _ = try ask([isOn ? "enable" : "disable", domain + "/" + label]) },
            source: { try source($0) },
            state: {
                let list = try ask(["list"]).stdout, disabled = try ask(["print-disabled", domain]).stdout
                return State(list: String(decoding: list, as: UTF8.self), disabled: String(decoding: disabled, as: UTF8.self))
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

    /// Every label that the files of a folder use, only to know which ones repeat. It looks
    /// behind links too, because macOS does. `nil` when there is one it cannot know.
    static func labels(in folder: String) -> [String]? {
        guard access(folder, F_OK) == 0 else { return errno == ENOENT ? [] : nil }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return nil }
        var labels: [String] = []
        for name in names where name.lowercased().hasSuffix(".plist") {
            let path = SafetyFS.join(SafetyFS.canonical(SafetyFS.split(folder + "/" + name)))
            // A link to nothing. macOS has nothing to read there either.
            if access(path, F_OK) != 0, errno == ENOENT { continue }
            var info = Darwin.stat()
            guard access(path, R_OK) == 0, lstat(path, &info) == 0, info.st_size < 1_000_000 else { return nil }
            if let label = read(path)?["Label"] as? String { labels.append(label) }
        }
        return labels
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

extension LaunchControl.State {
    /// From `launchctl list` (`pid`, status and label, by tabs) and
    /// `launchctl print-disabled` (`"label" => disabled`).
    init(list: String, disabled: String) {
        self.init()
        for line in list.split(separator: "\n").dropFirst() {
            let parts = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3 else { continue }
            loaded.insert(String(parts[2]))
            if Int32(parts[0]) != nil { running.insert(String(parts[2])) }
        }
        for line in disabled.split(separator: "\n") {
            guard let arrow = line.range(of: "\" => ", options: .backwards), let quote = line.firstIndex(of: "\""),
                quote < arrow.lowerBound
            else { continue }
            let label = String(line[line.index(after: quote)..<arrow.lowerBound])
            switch line[arrow.upperBound...].trimmingCharacters(in: .whitespaces) {
            case "disabled", "true": overrides[label] = false
            case "enabled", "false": overrides[label] = true
            default: break
            }
        }
    }
}
