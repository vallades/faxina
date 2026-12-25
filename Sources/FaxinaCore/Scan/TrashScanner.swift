import Darwin
import Foundation

/// What a Trash holds. Faxina never empties one: the Finder does.
public struct TrashSummary: Sendable, Equatable, Identifiable {
    public enum Content: Sendable, Equatable {
        /// `incomplete`: something inside could not be read, so there is more than `size`.
        case read(size: Int64, items: Int, incomplete: Bool)
        /// It is protected, or holds something that is.
        case protected
        /// macOS asks for Full Disk Access.
        case denied
        case unreadable
    }

    public var path: String
    /// Name of the external disk, or `nil` for the one in the home folder.
    public var volume: String?
    public var content: Content

    public var id: String { path }

    public var size: Int64 {
        if case .read(let size, _, _) = content { size } else { 0 }
    }
}

/// Measures the Trash of the home folder and of each external disk. Read only: this
/// type cannot remove anything.
public struct TrashScanner: Sendable {
    let protectedPaths: [String]
    let home: URL
    let volumes: [URL]

    /// `volumes` are the external disks to look at.
    public init(config: Config, home: URL, volumes: [URL]) {
        protectedPaths = config.protectedPaths
        self.home = home
        self.volumes = volumes
    }

    /// The disks the Finder shows, other than the startup one.
    public static func mountedVolumes() -> [URL] {
        (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? [])
            .filter { $0.path.hasPrefix("/Volumes/") }
    }

    /// Throws `CancellationError` when the task is cancelled.
    public func scan() throws -> [TrashSummary] {
        let exclusions = FileExclusions(protectedPaths: protectedPaths, home: home)
        // One meter for all, so that what two of them share counts once.
        let meter = RealSizeMeter()
        let own = SafetyFS.canonical(SafetyFS.split(home.path)) + [".Trash"]
        var found = [
            try measure(own, volume: nil, exclusions, meter)
                ?? TrashSummary(
                    path: SafetyFS.join(own), volume: nil, content: .read(size: 0, items: 0, incomplete: false))
        ]
        for volume in volumes {
            let base = SafetyFS.canonical(SafetyFS.split(volume.path))
            guard FileExclusions.isLocal(SafetyFS.join(base)) == true else { continue }
            if let summary = try measure(
                base + [".Trashes", String(getuid())], volume: volume.lastPathComponent, exclusions, meter)
            {
                found.append(summary)
            }
        }
        return found
    }

    /// `nil` when there is no Trash there.
    private func measure(
        _ components: [String], volume: String?, _ exclusions: FileExclusions, _ meter: RealSizeMeter
    ) throws -> TrashSummary? {
        try Task.checkCancellation()
        let path = SafetyFS.join(components)
        func summary(_ content: TrashSummary.Content) -> TrashSummary {
            TrashSummary(path: path, volume: volume, content: content)
        }
        // Also when what is protected is a folder above it.
        for count in 0...components.count {
            let folder = Array(components.prefix(count))
            let id = try? SafetyFS.lstat(SafetyFS.join(folder)).get().id
            if exclusions.isProtected(folder, id: id) { return summary(.protected) }
        }
        if exclusions.hasProtected(inside: components) { return summary(.protected) }
        let descriptor = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard descriptor >= 0 else {
            switch errno {
            // Some people put a file in its place, so that a disk never has one.
            case ENOENT, ENOTDIR: return nil
            case EPERM, EACCES: return summary(.denied)
            default: return summary(.unreadable)
            }
        }
        defer { close(descriptor) }

        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 * 1024, alignment: 8)
        defer { buffer.deallocate() }
        var names = Set<String>()
        let listed = AttributeReader.forEachEntry(of: descriptor, buffer: buffer) { names.insert($0.name) }
        let size = try? meter.measure(URL(fileURLWithPath: path, isDirectory: true)) { Task.isCancelled }
        try Task.checkCancellation()
        guard listed, let size else { return summary(.unreadable) }
        // The Finder keeps `.DS_Store` even in an empty Trash. Disks that cannot hold
        // attributes keep the ones of `name` in `._name`.
        let items = names.count { name in
            name != ".DS_Store" && name != "._.DS_Store"
                && !(name.hasPrefix("._") && names.contains(String(name.dropFirst(2))))
        }
        return summary(
            .read(
                size: items == 0 ? 0 : size.real, items: items,
                incomplete: size.errors > 0 || size.otherVolumes > 0))
    }
}
