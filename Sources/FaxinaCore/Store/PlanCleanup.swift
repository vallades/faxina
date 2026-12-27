import Foundation

extension PlanStore {
    static let daysKept = 30
    /// The newest ones stay however old they are.
    static let alwaysKept = 20

    /// Every search saves a plan, and nobody would remove them. Only takes files that this
    /// store itself named, from its own folder; anything else there stays. Not having removed
    /// one is no reason to bother anyone.
    @discardableResult
    public func removeOld(now: Date = Date()) -> Int {
        var info = stat()
        guard lstat(directory.deletingLastPathComponent().path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return 0 }
        let folder = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard folder >= 0 else { return 0 }
        defer { close(folder) }

        let suffix = ".json"
        let ids = ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { $0.hasSuffix(suffix) }
            .map { String($0.dropLast(suffix.count)) }
            .filter(Self.isScanID)
        let limit = now.addingTimeInterval(-Double(Self.daysKept) * 86_400)
        // As in the names, so that they can be compared as text.
        let oldest = DependencyScanner.planID(at: limit).prefix(15)
        var removed = 0
        for id in ids.sorted(by: >).dropFirst(Self.alwaysKept) where id.prefix(15) < oldest {
            let name = id + suffix
            // The name alone is not enough: the file may have been changed or copied here since.
            guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFREG,
                info.st_nlink == 1, info.st_uid == getuid(),
                TimeInterval(info.st_mtimespec.tv_sec) < limit.timeIntervalSince1970,
                TimeInterval(info.st_ctimespec.tv_sec) < limit.timeIntervalSince1970
            else { continue }
            if unlinkat(folder, name, 0) == 0 { removed += 1 }
        }
        return removed
    }
}
