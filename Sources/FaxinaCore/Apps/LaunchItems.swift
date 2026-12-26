import Foundation

/// Something that macOS starts by itself, as the file that asks for it says.
public struct LaunchItem: Sendable, Equatable, Identifiable {
    public enum Place: Sendable, Equatable {
        /// `~/Library/LaunchAgents`, the only one Faxina turns on and off.
        case mine
        /// `/Library/LaunchAgents`.
        case everyone
        /// `/Library/LaunchDaemons`: runs without anyone logged in.
        case system
    }

    public enum Start: Sendable, Equatable {
        case withTheMac, fromTimeToTime, whenAsked
    }

    /// Why it is only shown.
    public enum Lock: Sendable, Equatable {
        case notMine
        /// Another file has the same label: turning one off turns off both.
        case sharedLabel
        /// The label is, or looks like, one of the system's.
        case systemLabel
        case strangeLabel
        /// A file that could not be read may have the same label.
        case unsure
    }

    public var path: String
    public var label: String
    /// What it runs: the script, when the program only reads one. `nil` when the file
    /// does not say it in full.
    public var program: String?
    public var place: Place
    public var start: Start
    public var lock: Lock?
    /// What it should run is no longer there.
    public var isOrphan: Bool
    /// `nil` when Faxina has no way to know.
    public var isOn: Bool?
    public var isRunning: Bool
    var isLoaded: Bool
    /// Turned off in the system settings, where only the person can turn it on.
    public var isBlocked: Bool
    var identity: FileIdentity

    public var id: String { path }
}

public struct LaunchItemScan: Sendable, Equatable {
    public var items: [LaunchItem]
    public var skipped: [Skipped]
}

/// Reads the files that ask macOS to start something. Read only.
///
/// The three folders are fixed here. What apps register directly with macOS is not in
/// them, and there is no public way to list it.
public struct LaunchItemScanner: Sendable {
    private let home: [String]
    private let systemLibrary: URL
    private let exclusions: FileExclusions
    private let control: LaunchControl
    /// Whether the person turned it off in the system settings.
    private let isBlocked: @Sendable (String) -> Bool

    public init(
        config: Config, home: URL, systemLibrary: URL, control: LaunchControl,
        isBlocked: @escaping @Sendable (String) -> Bool
    ) {
        let home = SafetyFS.canonical(SafetyFS.split(home.path))
        self.home = home
        self.systemLibrary = systemLibrary
        self.control = control
        self.isBlocked = isBlocked
        exclusions = FileExclusions(
            protectedPaths: config.protectedPaths, home: URL(fileURLWithPath: SafetyFS.join(home)))
    }

    /// Throws when macOS does not say what is on.
    public func scan() throws -> LaunchItemScan {
        let state = try control.state()
        var scan = LaunchItemScan(items: [], skipped: [])
        let library = SafetyFS.join(SafetyFS.canonical(SafetyFS.split(systemLibrary.path)))
        read(SafetyFS.join(home + ["Library", "LaunchAgents"]), .mine, state, &scan)
        read(library + "/LaunchAgents", .everyone, state, &scan)
        read(library + "/LaunchDaemons", .system, state, &scan)
        // Also of what is protected or was left out: by the label, one turns off the other.
        // The daemons live apart, but the same label there is reason enough to stay away.
        var everyone = Dictionary(grouping: scan.items.filter { $0.place == .system }) { $0.label }.mapValues(\.count)
        var isSure = true
        for folder in [SafetyFS.join(home + ["Library", "LaunchAgents"]), library + "/LaunchAgents"] {
            guard let labels = LaunchControl.labels(in: folder) else {
                isSure = false
                continue
            }
            for label in labels { everyone[label, default: 0] += 1 }
        }
        for index in scan.items.indices where scan.items[index].lock == nil {
            if everyone[scan.items[index].label, default: 0] != 1 {
                scan.items[index].lock = .sharedLabel
            } else if !isSure {
                scan.items[index].lock = .unsure
            }
        }
        return scan
    }

    private func read(_ folder: String, _ place: LaunchItem.Place, _ state: LaunchControl.State, _ scan: inout LaunchItemScan) {
        guard case .success(let info) = SafetyFS.lstat(folder) else { return }
        func skip(_ path: String, _ reason: String) { scan.skipped.append(Skipped(path: path, reason: reason, unread: true)) }
        guard info.isDirectory else { return skip(folder, "é um link, e a Faxina não segue links") }
        guard !exclusions.isProtected(downTo: SafetyFS.split(folder)) else { return skip(folder, "está numa pasta protegida") }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else {
            return skip(folder, "não foi possível ler a pasta")
        }
        for name in names.sorted() where name.lowercased().hasSuffix(".plist") {
            let path = folder + "/" + name
            guard !exclusions.isProtected(downTo: SafetyFS.split(path)) else { continue }
            guard case .success(let file) = SafetyFS.lstat(path), file.mode & S_IFMT == S_IFREG else {
                skip(path, "não é um arquivo comum, e a Faxina não segue links")
                continue
            }
            guard let identity = try? PathGuard.identity(of: URL(fileURLWithPath: path)),
                let plist = LaunchControl.read(path), let label = plist["Label"] as? String, !label.isEmpty
            else {
                skip(path, "não foi possível entender o arquivo")
                continue
            }
            let program = Self.program(plist)
            // Apple's own stay out. The name alone does not prove that it is Apple's.
            if place != .mine, label.lowercased().hasPrefix("com.apple."), let program, Self.isPartOfTheSystem(program) { continue }
            var item = LaunchItem(
                path: path, label: label, program: program, place: place, start: Self.start(plist), lock: nil,
                isOrphan: Self.isMissing(plist), isOn: nil, isRunning: false, isLoaded: false, isBlocked: false, identity: identity)
            if place != .system {
                item.isRunning = state.running.contains(label)
                item.isLoaded = state.loaded.contains(label)
                item.isOn = state.overrides[label] ?? !(plist["Disabled"] as? Bool ?? false)
            }
            if place == .mine {
                item.isBlocked = isBlocked(path)
                if !LaunchControl.Job.isLabel(label) {
                    item.lock = .strangeLabel
                } else if LaunchControl.isOfTheSystem(label) {
                    item.lock = .systemLabel
                }
            } else {
                item.lock = .notMine
            }
            scan.items.append(item)
        }
    }

    // MARK: - What a file says

    private static func isPartOfTheSystem(_ program: String) -> Bool {
        let parts = SafetyFS.split(program)
        guard !parts.contains("..") else { return false }
        return ["/System/", "/usr/libexec/", "/usr/bin/", "/usr/sbin/", "/bin/", "/sbin/", "/Library/Apple/"]
            .contains(where: program.hasPrefix)
    }

    private static let interpreters: Set<String> = [
        "sh", "bash", "zsh", "dash", "ksh", "env", "python3", "python", "perl", "ruby", "node", "osascript", "open",
    ]

    /// The program and, when it only reads a script, the script.
    private static func files(_ plist: [String: Any]) -> [String] {
        let arguments = plist["ProgramArguments"] as? [String] ?? []
        guard let program = plist["Program"] as? String ?? arguments.first else { return [] }
        guard interpreters.contains((program as NSString).lastPathComponent),
            // An option before it could change what the path means.
            let script = arguments.dropFirst().first, script.hasPrefix("/")
        else { return [program] }
        return [program, script]
    }

    private static func program(_ plist: [String: Any]) -> String? {
        files(plist).last.flatMap { $0.hasPrefix("/") && !$0.utf8.contains(0) ? $0 : nil }
    }

    /// Only when it is certain: a disk that is not connected is not a program that is gone.
    private static func isMissing(_ plist: [String: Any]) -> Bool {
        files(plist).contains { file in
            guard file.hasPrefix("/"), !file.hasPrefix("/Volumes/"), !file.utf8.contains(0) else { return false }
            return access(file, F_OK) != 0 && errno == ENOENT
        }
    }

    private static func start(_ plist: [String: Any]) -> LaunchItem.Start {
        if plist["RunAtLoad"] as? Bool == true { return .withTheMac }
        if let keep = plist["KeepAlive"], keep as? Bool != false { return .withTheMac }
        return plist["StartInterval"] != nil || plist["StartCalendarInterval"] != nil ? .fromTimeToTime : .whenAsked
    }
}

/// Turns the agents of the person on and off. No file is changed nor removed: macOS
/// keeps note of what is off, and it can be undone.
public struct LaunchItemSwitch: Sendable {
    public enum Result: Sendable, Equatable {
        case done
        /// It is as asked from the next login on, and why it is not yet.
        case later(String)
        case refused(String)
        case failed(String)
    }

    public static let planID = "itens-de-inicio"
    private let scanner: LaunchItemScanner
    private let control: LaunchControl
    private let history: HistoryStore

    public init(scanner: LaunchItemScanner, control: LaunchControl, history: HistoryStore) {
        self.scanner = scanner
        self.control = control
        self.history = history
    }

    /// Looks at the file again first: what the person saw is what changes, or nothing does.
    public func set(_ item: LaunchItem, on: Bool) -> Result {
        let changed = "Mudou desde a verificação. Confira de novo."
        do {
            guard let now = try scanner.scan().items.first(where: { $0.path == item.path }),
                now.identity == item.identity, now.label == item.label, now.program == item.program
            else { return .refused(changed) }
            guard now.place == .mine, now.lock == nil else { return .refused("A Faxina não mexe neste item.") }
            guard !on || !now.isBlocked else { return .refused("Foi desligado nos Ajustes do Sistema: ligue por lá.") }
            guard now.isOn != on || (!on && (now.isRunning || now.isLoaded)) else { return .done }
            // An app can also register an agent from inside itself.
            if let loaded = try control.source(now.label), !LaunchControl.isSame(loaded, now.path) {
                return .refused("Outro programa que está rodando usa o mesmo nome.")
            }
        } catch {
            return .failed(Self.describe(error))
        }

        var entry = HistoryEntry(
            date: Date(), operationID: UUID().uuidString, planID: Self.planID, ruleID: item.label, path: item.path,
            action: on ? .turnOn : .turnOff, size: 0, outcome: .started)
        do {
            try history.append(entry)
        } catch {
            return .failed("Não foi possível gravar o histórico, então nada mudou: \(Self.describe(error))")
        }
        let result = act(item, on)
        switch result {
        case .done: entry.outcome = .done
        case .later(let detail):
            entry.outcome = .done
            entry.detail = detail
        case .refused(let detail), .failed(let detail):
            entry.outcome = .failed
            entry.detail = detail
        }
        entry.date = Date()
        do {
            try history.append(entry)
        } catch {
            return .later("Mudou, mas o histórico não foi gravado: \(Self.describe(error))")
        }
        return result
    }

    private func act(_ item: LaunchItem, _ on: Bool) -> Result {
        do {
            try control.setEnabled(item.label, on)
        } catch {
            return .failed(Self.describe(error))
        }
        // What counts is what macOS says, not that it accepted. It may also not answer.
        let state = try? control.state()
        if let state, state.overrides[item.label] != on { return .failed("O macOS não guardou a mudança.") }
        do {
            if on {
                try control.start(item.label, item.path)
            } else {
                _ = try control.stop(item.label, item.path)
            }
            return state == nil ? .later("O macOS aceitou o pedido, mas não deu para confirmar. Confira na lista.") : .done
        } catch {
            return .later(
                on ? "Ligado. Ele só começa quando você entrar de novo no Mac."
                    : "Desligado, mas continua rodando até você sair ou reiniciar o Mac.")
        }
    }

    private static func describe(_ error: any Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? SystemMessage.describe(error)
    }
}
