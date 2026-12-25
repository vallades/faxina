import Darwin
import Foundation

public struct SizeMeasurement: Equatable, Sendable {
    /// Sum of allocated blocks of every entry.
    public var apparent: Int64
    /// Allocated blocks counting hard links and APFS clones once per meter instance.
    public var real: Int64
    public var fileCount: Int
    /// Entries that could not be read.
    public var errors: Int
    /// Folders where another volume is mounted; their contents are not counted.
    public var otherVolumes = 0

    public init(apparent: Int64, real: Int64, fileCount: Int, errors: Int) {
        self.apparent = apparent
        self.real = real
        self.fileCount = fileCount
        self.errors = errors
    }
}

/// Keeps what it has already counted, so shared blocks are counted once across calls.
///
/// ## What the numbers mean
/// - `apparent` is what `du -l` shows: `st_blocks * 512` of every entry, the folder itself
///   included, every hard link and every clone counted in full.
/// - `real` is the space those entries occupy together, counting each shared thing once per
///   meter: hard links by device + inode, full APFS clones by device + clone id, and
///   partially modified clones by their physical blocks. Measuring a folder again (or a
///   parent of a measured one) adds nothing for what was already counted.
/// - `fileCount` counts entries that are not directories (symlinks included).
///
/// ## Limits: `real` is not a promise of free space
/// - Blocks also held by something outside the measured folders (a pnpm store, a clone or
///   hard link elsewhere) are counted, but deleting the measured folders does not free them.
/// - Blocks held by APFS local snapshots are not freed until the snapshot expires.
/// - A partially modified clone whose unmodified siblings are smaller than
///   `extentThreshold` may have its shared blocks counted twice (less than that per file).
/// - A partially modified compressed file, or one that cannot be opened, contributes only
///   its private bytes.
/// - Directory metadata, extended attributes and APFS bookkeeping are not included.
public final class RealSizeMeter: @unchecked Sendable {
    /// Full clones at least this large also record their physical blocks, so that a
    /// partially modified sibling is not counted twice. Smaller ones are told apart by
    /// clone id only, which needs no `open` per file.
    static let extentThreshold: Int64 = 256 * 1024

    /// Everything counted so far on one device.
    private struct Counted {
        var directories: Set<UInt64> = []
        var hardLinks: Set<UInt64> = []
        var cloneGroups: Set<UInt64> = []
        var blocks = BlockSet()
    }

    private let lock = NSLock()
    private var counted: [Int32: Counted] = [:]

    public init() {}

    /// Read only. Throws only if `directory` itself cannot be inspected. Once
    /// `isCancelled` says so, it stops with what it has counted: not to be shown.
    public func measure(_ directory: URL, isCancelled: () -> Bool = { false }) throws -> SizeMeasurement {
        // Listing an iCloud "dataless" folder would download it; fail with an error instead.
        let policy = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
        setiopolicy_np(
            IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD,
            IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        defer { setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, max(policy, 0)) }

        var total = SizeMeasurement(apparent: 0, real: 0, fileCount: 0, errors: 0)
        let root: EntryAttributes = try directory.withUnsafeFileSystemRepresentation { path in
            guard let path, let entry = AttributeReader.attributes(of: path) else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            return entry
        }

        guard root.isDirectory else {
            total.apparent = root.allocated
            total.fileCount = 1
            let parent = directory.deletingLastPathComponent().withUnsafeFileSystemRepresentation {
                $0.map { open($0, O_RDONLY | O_DIRECTORY | O_CLOEXEC) } ?? -1
            }
            defer { if parent >= 0 { close(parent) } }
            total.real = claim(root, in: parent, name: directory.lastPathComponent)
            return total
        }

        total.apparent = root.allocated
        let rootDescriptor = directory.withUnsafeFileSystemRepresentation {
            $0.map { open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) } ?? -1
        }
        guard rootDescriptor >= 0 else {
            total.errors = 1
            total.real = root.allocated
            return total
        }
        defer { close(rootDescriptor) }
        var opened = stat()
        guard fstat(rootDescriptor, &opened) == 0 else {
            total.errors = 1
            return total
        }
        walk(rootDescriptor, device: opened.st_dev, into: &total, isCancelled: isCancelled)
        return total
    }

    /// Depth first, keeping only the root and the directory being listed open.
    private func walk(
        _ root: Int32, device: Int32, into total: inout SizeMeasurement, isCancelled: () -> Bool
    ) {
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 128 * 1024, alignment: 8)
        defer { buffer.deallocate() }

        var pending = [""]
        while !isCancelled(), let relative = pending.popLast() {
            let descriptor = relative.isEmpty ? root : Self.openDirectory(relative, under: root)
            guard descriptor >= 0 else {
                total.errors += 1
                continue
            }
            defer { if descriptor != root { close(descriptor) } }

            var info = stat()
            guard fstat(descriptor, &info) == 0 else {
                total.errors += 1
                continue
            }
            if info.st_dev != device {
                total.otherVolumes += 1
                continue
            }
            // A directory seen before keeps its bytes with whoever counted it first.
            let firstVisit = withCounted(info.st_dev) { $0.directories.insert(UInt64(info.st_ino)).inserted }
            if relative.isEmpty, firstVisit { total.real += Int64(info.st_blocks) * 512 }

            let listed = AttributeReader.forEachEntry(of: descriptor, buffer: buffer) { entry in
                if entry.error != 0 {
                    total.errors += 1
                    return
                }
                total.apparent += entry.allocated
                if entry.isDirectory {
                    if firstVisit { total.real += entry.allocated }
                    pending.append(relative.isEmpty ? entry.name : relative + "/" + entry.name)
                } else {
                    total.fileCount += 1
                    if firstVisit { total.real += claim(entry, in: descriptor, name: entry.name) }
                }
            }
            if !listed { total.errors += 1 }
        }
    }

    /// The bytes of a non-directory that no earlier entry accounted for, now marked as counted.
    private func claim(_ entry: EntryAttributes, in directory: Int32, name: String) -> Int64 {
        let mayShare = entry.extendedFlags & UInt64(EF_MAY_SHARE_BLOCKS) != 0
        if entry.linkCount > 1,
            !withCounted(entry.device, { $0.hardLinks.insert(entry.fileID).inserted })
        {
            return 0
        }
        guard mayShare, entry.allocated > 0 else { return entry.allocated }

        if entry.extendedFlags & UInt64(EF_SHARES_ALL_BLOCKS) != 0 {
            // Pure clones have the same clone id.
            guard withCounted(entry.device, { $0.cloneGroups.insert(entry.cloneID).inserted }) else { return 0 }
            guard entry.allocated >= Self.extentThreshold else { return entry.allocated }
        } else if entry.privateSize >= entry.allocated {
            // Flagged as a clone once, but nothing shares its blocks any more.
            return entry.allocated
        }

        // Partially shared (or large): only the physical blocks tell what is new.
        let extents = PhysicalExtent.map(directory: directory, name: name)
        if extents.isEmpty {
            let sharesAll = entry.extendedFlags & UInt64(EF_SHARES_ALL_BLOCKS) != 0
            return sharesAll ? entry.allocated : min(entry.privateSize, entry.allocated)
        }
        let mapped = extents.reduce(0) { $0 + $1.length }
        let added = withCounted(entry.device) { counted in
            extents.reduce(0) { $0 + counted.blocks.insert($1) }
        }
        // Whatever has no extent (e.g. a resource fork) is private to this file.
        return min(entry.allocated, added + max(0, entry.allocated - mapped))
    }

    private func withCounted<T>(_ device: Int32, _ body: (inout Counted) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&counted[device, default: Counted()])
    }

    /// Opens `relative` below `root` without following any symlink on the way.
    private static func openDirectory(_ relative: String, under root: Int32) -> Int32 {
        let flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC
        let descriptor = openat(root, relative, flags | O_NOFOLLOW_ANY)
        guard descriptor < 0, errno == ENAMETOOLONG else { return descriptor }

        // Longer than PATH_MAX: go down one component at a time.
        var current = root
        for component in relative.split(separator: "/") {
            let next = openat(current, String(component), flags | O_NOFOLLOW)
            if current != root { close(current) }
            guard next >= 0 else { return next }
            current = next
        }
        return current
    }
}
