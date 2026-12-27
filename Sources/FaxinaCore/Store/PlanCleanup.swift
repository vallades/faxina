import Foundation

extension PlanStore {
    static let daysKept = 30
    /// The newest ones stay however old they are.
    static let alwaysKept = 20

    /// Every search saves a plan, and nobody would remove them. Only takes files that this
    /// store itself named, from its own folder; anything else there stays. Not having removed
    /// one is no reason to bother anyone.
    ///
    /// - Parameter waiting: the plan of an assistant that the person did not see yet stays.
    @discardableResult
    public func removeOld(waiting: SuggestionStore) -> Int {
        var info = stat()
        guard lstat(directory.deletingLastPathComponent().path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return 0 }
        let folder = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard folder >= 0 else { return 0 }
        defer { close(folder) }

        let today = now()
        let limit = today.addingTimeInterval(-Double(Self.daysKept) * 86_400)
        let clock = DependencyScanner.planClock()
        var plans: [(name: String, named: Date, touched: TimeInterval)] = []
        for name in Self.names(in: folder) where name.hasSuffix(".json") {
            let id = String(name.dropLast(5))
            // A date from when the clock was ahead would take the place of a newer plan.
            guard Self.isScanID(id), let named = clock.date(from: String(id.prefix(15))), named <= today,
                fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFREG,
                info.st_nlink == 1, info.st_uid == getuid()
            else { continue }
            plans.append((name, named, TimeInterval(max(info.st_mtimespec.tv_sec, info.st_ctimespec.tv_sec))))
        }
        let spared = ((try? waiting.current()) ?? nil).map { $0 + ".json" }
        var removed = 0
        for plan in plans.sorted(by: { ($0.named, $0.name) > ($1.named, $1.name) }).dropFirst(Self.alwaysKept) {
            // The name alone is not enough: the file may have been changed or copied here since.
            guard plan.named < limit, plan.touched < limit.timeIntervalSince1970, plan.name != spared else { continue }
            if unlinkat(folder, plan.name, 0) == 0 { removed += 1 }
        }
        return removed
    }

    /// Of the open folder, and not of whatever has its path by now.
    private static func names(in folder: Int32) -> [String] {
        let copy = dup(folder)
        guard copy >= 0 else { return [] }
        guard let stream = fdopendir(copy) else {
            close(copy)
            return []
        }
        defer { closedir(stream) }
        var names: [String] = []
        while let entry = readdir(stream) {
            names.append(
                withUnsafePointer(to: &entry.pointee.d_name) {
                    String(cString: UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self))
                })
        }
        return names
    }
}
