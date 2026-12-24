import Foundation

public struct InUseError: Error, Equatable, Sendable, LocalizedError {
    /// In Portuguese.
    public var message: String
    public var errorDescription: String? { message }
    public init(_ message: String) { self.message = message }
}

public struct OpenProcess: Equatable, Sendable {
    public var pid: Int32
    public var command: String
    public var path: String

    public init(pid: Int32, command: String, path: String) {
        self.pid = pid
        self.command = command
        self.path = path
    }

    /// Why its presence stops a removal. The indexer cannot be closed, only waited for.
    var refusal: String {
        if ["mdworker", "mdworker_shared"].contains(command) {
            return "O Spotlight está lendo isto agora. Espere um pouco e tente de novo."
        }
        return "Em uso pelo processo \(command) (pid \(pid)). Feche-o e tente de novo."
    }
}

/// What processes have open at one moment.
public struct InUseSnapshot: Sendable {
    struct File: Sendable {
        /// As reported, for showing to the user.
        var path: String
        /// In comparison form, see `comparable`.
        var components: [String]
        var isWorkingDirectory: Bool
    }

    struct User: Sendable {
        var pid: Int32
        var command: String
        var files: [File]
    }

    var processes: [User]

    /// Processes with a file open or mapped inside `folder` (or working in it), or
    /// with their working directory anywhere inside `project`.
    public func users(of folder: String, project: String) -> [OpenProcess] {
        let folders = Self.spellings(of: folder)
        let projects = Self.spellings(of: project)
        return processes.compactMap { process in
            let hit = process.files.first { Self.isInside($0, folders) }
                ?? process.files.first { $0.isWorkingDirectory && Self.isInside($0, projects) }
            return hit.map { OpenProcess(pid: process.pid, command: process.command, path: $0.path) }
        }
    }

    private static func isInside(_ file: File, _ roots: [[String]]) -> Bool {
        roots.contains { file.components.starts(with: $0) }
    }

    /// The path as written and as the kernel would name it, so that a caller's
    /// link, relative path or `/System/Volumes/Data` prefix cannot hide a user.
    static func spellings(of path: String) -> [[String]] {
        var paths = [path]
        if let resolved = SafetyFS.realPath(path) { paths.append(resolved) }
        // Unlike `realpath`, this also folds firmlinks.
        let descriptor = open(path, O_EVTONLY | O_CLOEXEC)
        if descriptor >= 0 {
            defer { close(descriptor) }
            var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            if fcntl(descriptor, F_GETPATH, &buffer) != -1 {
                let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
                paths.append(String(decoding: bytes, as: UTF8.self))
            }
        }
        return paths.map { comparable(SafetyFS.split($0)) }
    }

    /// Case is ignored (Unicode normalization already is, by `String`), and
    /// control characters are written the way lsof writes them: it prints byte
    /// 1 as `^A`, which cannot be told apart from those two characters.
    static func comparable(_ components: [String]) -> [String] {
        SafetyFS.folded(components.map { component in
            guard component.utf8.contains(where: isCaretEscaped) else { return component }
            var bytes: [UInt8] = []
            for byte in component.utf8 {
                if isCaretEscaped(byte) {
                    bytes += [UInt8(ascii: "^"), byte + 0x40]
                } else {
                    bytes.append(byte)
                }
            }
            return String(decoding: bytes, as: UTF8.self)
        })
    }

    /// Control characters other than `\b \t \n \f \r`, which lsof writes so.
    private static func isCaretEscaped(_ byte: UInt8) -> Bool {
        byte > 0 && byte < 0x20 && ![0x08, 0x09, 0x0A, 0x0C, 0x0D].contains(byte)
    }
}

/// Asks `lsof` which files the processes of this user have open.
///
/// Known limits, where something is in use and is not reported:
/// - processes of other users, root included, which lsof does not show to us;
/// - a program that has read its files and closed them, with its working
///   directory outside the project (`node /project/server.js` run from `/`);
/// - a file opened through a hard link that lives elsewhere;
/// - anything opened after the snapshot.
public struct InUseGuard: Sendable {
    public let executableURL: URL
    public let timeout: TimeInterval

    public init() {
        self.init(executableURL: URL(fileURLWithPath: "/usr/sbin/lsof"))
    }

    public init(executableURL: URL, timeout: TimeInterval = 60) {
        self.executableURL = executableURL
        self.timeout = timeout
    }

    /// The kernel cuts the *start* off a path that does not fit in `MAXPATHLEN`
    /// (1024), at a component boundary. Components have up to 255 bytes, so any
    /// name at least this long may be only the tail of the real one, and is
    /// checked against the file's device and inode.
    private static let longPath = 760

    /// Throws `InUseError` when lsof cannot give a believable answer.
    public func snapshot() throws -> InUseSnapshot {
        let result = try listing()
        var processes = try Self.parse(result.stdout)

        // A listing that misses the caller, or misnames where it is, proves
        // nothing about the other processes.
        let ownPID = getpid()
        let current = FileManager.default.currentDirectoryPath
        let expected = current.isEmpty ? [] : InUseSnapshot.spellings(of: current)
        let seesItself = processes.contains { process in
            process.pid == ownPID && process.files.contains { file in
                file.isWorkingDirectory && (expected.isEmpty || expected.contains(file.components))
            }
        }
        guard seesItself else {
            throw InUseError("a lista do lsof não mostra o próprio processo da Faxina, então não é confiável")
        }

        processes.removeAll { $0.pid == ownPID || $0.pid == result.pid }
        return InUseSnapshot(processes: processes.sorted { $0.pid < $1.pid })
    }

    private func listing() throws -> ProcessRunner.Output {
        let result: ProcessRunner.Output
        do {
            result = try ProcessRunner.run(
                executableURL: executableURL,
                // -b and -w: no kernel calls that may block, and no warnings
                // about skipping them. Fields end in NUL.
                arguments: ["-b", "-w", "-n", "-P", "-F", "pcfnDi0"],
                // In the C locale every non-ASCII byte is escaped, reversibly.
                environment: ["LC_ALL": "C"],
                directory: URL(fileURLWithPath: "/"),
                timeout: timeout)
        } catch ProcessRunner.Failure.timedOut {
            throw InUseError("o lsof não respondeu em \(Int(timeout.rounded(.up)))s")
        } catch ProcessRunner.Failure.unreadable(let code) {
            throw InUseError("não foi possível ler a resposta do lsof: \(SystemMessage.describe(errno: code))")
        } catch ProcessRunner.Failure.signalled {
            throw InUseError("o lsof foi encerrado por um sinal")
        } catch {
            throw InUseError("não foi possível executar o lsof: \(SystemMessage.describe(error))")
        }
        // lsof exits with 1 for harmless reasons, so the output decides.
        guard result.status == 0 || result.status == 1 else {
            throw InUseError("o lsof terminou com o código de saída \(result.status)")
        }
        // Warnings are off, so anything here is a real failure, and the listing
        // may have stopped half way.
        guard result.stderr.isEmpty else {
            throw InUseError("o lsof avisou de um problema (código de saída \(result.status))")
        }
        return result
    }

    // MARK: - Reading the listing

    private struct Record {
        var descriptor: [UInt8]
        var name: [UInt8]?
        var device: UInt64?
        var inode: UInt64?
    }

    private static var unreadable: InUseError {
        InUseError("não foi possível interpretar a resposta do lsof")
    }

    /// With `-F ...0` every field ends in NUL and every process or file set is
    /// followed by a newline, so a complete listing ends in NUL, newline.
    private static func parse(_ output: Data) throws -> [InUseSnapshot.User] {
        guard !output.isEmpty else { throw InUseError("o lsof não devolveu nenhum processo") }
        var fields = output.split(separator: 0, omittingEmptySubsequences: false)
        guard fields.count > 1, let end = fields.popLast(), end.elementsEqual([UInt8(ascii: "\n")]) else {
            throw InUseError("a resposta do lsof veio incompleta")
        }

        var processes: [InUseSnapshot.User] = []
        var record: Record?
        // Many processes share the same libraries; fold each name only once.
        var known: [[UInt8]: [(String, [String])]] = [:]

        func finishRecord() throws {
            guard let finished = record else { return }
            record = nil
            // Sockets, pipes and the like have no path.
            guard let name = finished.name, !processes.isEmpty else { return }
            var names = [name]
            if name.count >= longPath, name.first == UInt8(ascii: "/") || finished.inode != nil {
                switch fullNames(name, of: finished) {
                case .found(let found): names = found
                // Removing a folder cannot touch a file that is already gone.
                case .deleted: return
                case .unknown:
                    let process = processes[processes.count - 1]
                    throw InUseError(
                        "o processo \(process.command) (pid \(process.pid)) tem aberto um caminho "
                            + "longo demais para ser conferido")
                }
            }
            let isWorkingDirectory = finished.descriptor.elementsEqual("cwd".utf8)
            for name in names where name.first == UInt8(ascii: "/") {
                let spellings = known[name] ?? withoutNotes(name).map { bytes in
                    let path = String(decoding: bytes, as: UTF8.self)
                    return (path, InUseSnapshot.comparable(SafetyFS.split(path)))
                }
                known[name] = spellings
                for (path, components) in spellings {
                    processes[processes.count - 1].files.append(InUseSnapshot.File(
                        path: path, components: components, isWorkingDirectory: isWorkingDirectory))
                }
            }
        }

        for field in fields {
            var bytes = field
            if bytes.first == UInt8(ascii: "\n") { bytes = bytes.dropFirst() }
            guard let identifier = bytes.first else { throw unreadable }
            let value = bytes.dropFirst()
            let text = String(decoding: value, as: UTF8.self)
            switch identifier {
            case UInt8(ascii: "p"):
                try finishRecord()
                guard let pid = Int32(text) else { throw unreadable }
                processes.append(InUseSnapshot.User(pid: pid, command: "", files: []))
            case UInt8(ascii: "c"):
                guard !processes.isEmpty else { throw unreadable }
                processes[processes.count - 1].command =
                    String(decoding: try unescape(value), as: UTF8.self)
            case UInt8(ascii: "f"):
                try finishRecord()
                guard !processes.isEmpty else { throw unreadable }
                record = Record(descriptor: Array(value))
            case UInt8(ascii: "n"):
                guard record != nil else { throw unreadable }
                record?.name = try unescape(value)
            case UInt8(ascii: "D"):
                guard record != nil, text.hasPrefix("0x"),
                      let device = UInt64(text.dropFirst(2), radix: 16)
                else { throw unreadable }
                record?.device = device
            case UInt8(ascii: "i"):
                guard record != nil, let inode = UInt64(text) else { throw unreadable }
                record?.inode = inode
            default:
                throw unreadable
            }
        }
        try finishRecord()
        guard !processes.isEmpty else { throw unreadable }
        return processes
    }

    /// Undoes lsof's escaping in the C locale: `\\`, `\b \f \n \r \t` and `\xNN`.
    /// (`^A` and friends are left alone, see `InUseSnapshot.comparable`.)
    private static func unescape(_ value: Data) throws -> [UInt8] {
        let backslash = UInt8(ascii: "\\")
        var result: [UInt8] = []
        result.reserveCapacity(value.count)
        var rest = value[...]
        while let byte = rest.popFirst() {
            guard byte == backslash else {
                result.append(byte)
                continue
            }
            switch rest.popFirst() {
            case backslash: result.append(backslash)
            case UInt8(ascii: "b"): result.append(0x08)
            case UInt8(ascii: "t"): result.append(0x09)
            case UInt8(ascii: "n"): result.append(0x0A)
            case UInt8(ascii: "f"): result.append(0x0C)
            case UInt8(ascii: "r"): result.append(0x0D)
            case UInt8(ascii: "x"):
                let digits = String(decoding: rest.prefix(2), as: UTF8.self)
                guard digits.utf8.count == 2, let decoded = UInt8(digits, radix: 16) else {
                    throw unreadable
                }
                result.append(decoded)
                rest = rest.dropFirst(2)
            default:
                throw unreadable
            }
        }
        return result
    }

    /// The name, plus what it would be without a note lsof appended to it, such
    /// as `(deleted)` or the `(server:/export)` of a network volume. Both are
    /// kept, because a file may really be named like that. Ordinary names such
    /// as `folder (copy)` are not taken for notes.
    private static func withoutNotes(_ name: [UInt8]) -> [[UInt8]] {
        var result = [name]
        guard name.last == UInt8(ascii: ")") else { return result }
        for index in name.indices.dropLast() where name[index] == 0x20 && name[index + 1] == UInt8(ascii: "(") {
            let note = String(decoding: name[(index + 2)..<(name.count - 1)], as: UTF8.self)
            if note == "deleted" || note == "revoked" || note.hasPrefix("/dev/") || note.contains(":") {
                result.append(Array(name[..<index]))
            }
        }
        return result
    }

    private enum FullName {
        /// Every name the file may go by.
        case found([[UInt8]])
        case deleted
        case unknown
    }

    /// The whole path of a file whose reported name may have lost its start.
    ///
    /// A name cut short can still reach the file by another route (`/var/…` is
    /// what is left of `/private/var/…`), so reaching it proves nothing about
    /// which folder holds it: the kernel is asked as well, and both names count.
    private static func fullNames(_ name: [UInt8], of record: Record) -> FullName {
        guard let device = record.device, let inode = record.inode else { return .unknown }
        // By identity; unlike lsof, this takes a large buffer.
        var volume = fsid_t()
        volume.val.0 = Int32(truncatingIfNeeded: device)
        var buffer = [CChar](repeating: 0, count: 8192)
        var kernel: [UInt8]?
        if fsgetpath(&buffer, buffer.count, &volume, inode) > 0 {
            kernel = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        }
        let failure = errno
        // The reported name is kept when it leads to the file: with several hard
        // links, the kernel may answer with a different one.
        if case .success(let info) = SafetyFS.lstat(String(decoding: name, as: UTF8.self)),
           info.id.inode == inode,
           UInt32(truncatingIfNeeded: info.id.device) == UInt32(truncatingIfNeeded: device) {
            return .found(kernel.map { $0 == name ? [name] : [$0, name] } ?? [name])
        }
        if let kernel { return .found([kernel]) }
        // "No such file" is only believed from a volume that does answer: its
        // root (inode 2) has to be found.
        guard failure == ENOENT, fsgetpath(&buffer, buffer.count, &volume, 2) > 0 else { return .unknown }
        return .deleted
    }
}
