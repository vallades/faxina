import Foundation

/// Thin POSIX helpers shared by `PathGuard` and `GitGuard`.
enum SafetyFS {
    struct ID: Hashable {
        var device: UInt64
        var inode: UInt64
    }

    struct Info {
        var id: ID
        var mode: mode_t
        var changeTime: Date

        var isDirectory: Bool { mode & S_IFMT == S_IFDIR }
        var isSymbolicLink: Bool { mode & S_IFMT == S_IFLNK }
    }

    struct Failure: Error {
        var code: Int32

        var isMissing: Bool { code == ENOENT || code == ENOTDIR }
        func describe(_ path: String) -> String {
            isMissing ? path : "\(path): \(SystemMessage.describe(errno: code))"
        }
    }

    static func lstat(_ path: String) -> Result<Info, Failure> {
        var buffer = Darwin.stat()
        guard Darwin.lstat(path, &buffer) == 0 else { return .failure(Failure(code: errno)) }
        return .success(info(buffer))
    }

    static func stat(_ path: String) -> Result<Info, Failure> {
        var buffer = Darwin.stat()
        guard fstatat(AT_FDCWD, path, &buffer, 0) == 0 else { return .failure(Failure(code: errno)) }
        return .success(info(buffer))
    }

    private static func info(_ buffer: Darwin.stat) -> Info {
        Info(
            id: ID(device: UInt64(truncatingIfNeeded: buffer.st_dev), inode: UInt64(buffer.st_ino)),
            mode: buffer.st_mode,
            changeTime: Date(
                timeIntervalSince1970: TimeInterval(buffer.st_ctimespec.tv_sec)
                    + TimeInterval(buffer.st_ctimespec.tv_nsec) / 1_000_000_000))
    }

    /// Components of an absolute file URL, without `.` and empty ones.
    /// `nil` for anything that cannot be handed to the kernel faithfully.
    static func components(of url: URL) -> [String]? {
        guard url.isFileURL, !url.path(percentEncoded: false).utf8.contains(0) else { return nil }
        let path = url.path
        guard path.hasPrefix("/") else { return nil }
        return split(path)
    }

    /// Splits on the `/` byte: splitting by `Character` would miss a slash
    /// followed by a combining mark.
    static func split(_ path: String) -> [String] {
        path.utf8.split(separator: UInt8(ascii: "/"))
            .map { String(decoding: $0, as: UTF8.self) }
            .filter { $0 != "." }
    }

    static func join(_ components: some Sequence<String>) -> String {
        "/" + components.joined(separator: "/")
    }

    static func folded(_ components: [String]) -> [String] {
        components.map { $0.folding(options: .caseInsensitive, locale: nil) }
    }

    static func collapsingDotDot(_ components: [String]) -> [String] {
        var result: [String] = []
        for component in components {
            if component == ".." {
                _ = result.popLast()
            } else {
                result.append(component)
            }
        }
        return result
    }

    static func realPath(_ path: String) -> String? {
        guard let resolved = Darwin.realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Physical form of a path that may not exist: the deepest existing part is
    /// resolved, the rest is appended as written.
    static func canonical(_ components: [String]) -> [String] {
        for count in stride(from: components.count, through: 0, by: -1) {
            if let resolved = realPath(join(components.prefix(count))) {
                return split(resolved) + components.dropFirst(count)
            }
        }
        return components
    }

    /// Identities of the path itself and of everything it goes through, links
    /// and their destinations alike. Removing any of them would affect the path.
    static func chain(_ components: [String]) -> Set<ID> {
        var result = Set<ID>()
        for list in [components, canonical(components)] {
            for count in 0...list.count {
                let prefix = join(list.prefix(count))
                if case .success(let info) = stat(prefix) { result.insert(info.id) }
                if case .success(let info) = lstat(prefix) { result.insert(info.id) }
            }
        }
        return result.union(hops(components))
    }

    /// Follows links one at a time: a link in the middle of a chain is neither in
    /// the path as written nor in where it ends.
    private static func hops(_ components: [String]) -> Set<ID> {
        var result = Set<ID>()
        var resolved: [String] = []
        var pending = components
        var followed = 0
        while !pending.isEmpty {
            let name = pending.removeFirst()
            if name == ".." {
                _ = resolved.popLast()
                continue
            }
            let path = join(resolved + [name])
            guard case .success(let info) = lstat(path) else { break }
            result.insert(info.id)
            guard info.isSymbolicLink else {
                resolved.append(name)
                continue
            }
            followed += 1
            guard followed <= 32,
                  let target = try? FileManager.default.destinationOfSymbolicLink(atPath: path)
            else { break }
            if target.hasPrefix("/") { resolved = [] }
            pending = split(target) + pending
        }
        return result
    }
}
