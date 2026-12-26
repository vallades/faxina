import CryptoKit
import Darwin
import Foundation

/// The content of open files: reading it, writing it, and reading it back.
enum ArchiveFile {
    /// `isDisk`: the problem was on the disk that receives the copy.
    struct Failure: Error {
        var code: Int32
        var isDisk: Bool
    }

    static let chunk = 4 << 20

    /// Reads to the end, handing over each piece.
    static func read(_ descriptor: Int32, isDisk: Bool = false, _ body: (UnsafeRawBufferPointer) throws -> Void) throws {
        // Reading gigabytes must not push everything else out of memory.
        _ = fcntl(descriptor, F_NOCACHE, 1)
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: chunk, alignment: Int(getpagesize()))
        defer { buffer.deallocate() }
        var offset: off_t = 0
        while true {
            try Task.checkCancellation()
            let count = pread(descriptor, buffer.baseAddress, chunk, offset)
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { throw Failure(code: errno, isDisk: isDisk) }
            if count == 0 { return }
            try body(UnsafeRawBufferPointer(rebasing: buffer[..<count]))
            offset += off_t(count)
        }
    }

    static func write(_ bytes: UnsafeRawBufferPointer, to descriptor: Int32, at offset: Int64 = 0) throws {
        var written = 0
        while written < bytes.count {
            let count = pwrite(
                descriptor, bytes.baseAddress! + written, bytes.count - written, off_t(offset) + off_t(written))
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { throw Failure(code: count < 0 ? errno : EIO, isDisk: true) }
            written += count
        }
    }

    /// How much of `bytes`, that belong at `offset`, is already in the file, which goes up
    /// to `end`. When it stops matching, the file is cut there, as long as it has nothing
    /// but zeros from then on. `nil`, with the file untouched, when it has something else.
    static func keep(
        _ descriptor: Int32, from offset: Int64, to end: Int64, matching bytes: UnsafeRawBufferPointer
    ) throws -> Int64? {
        let piece = UnsafeMutableRawBufferPointer.allocate(byteCount: chunk, alignment: Int(getpagesize()))
        defer { piece.deallocate() }
        func read(at place: Int64, _ wanted: Int64) throws -> Int {
            while true {
                try Task.checkCancellation()
                let count = pread(descriptor, piece.baseAddress, Int(min(wanted, Int64(chunk))), off_t(place))
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw Failure(code: count < 0 ? errno : EIO, isDisk: true) }
                return count
            }
        }
        let wanted = min(Int64(bytes.count), end - offset)
        var same: Int64 = 0
        while same < wanted {
            let count = try read(at: offset + same, wanted - same)
            if memcmp(piece.baseAddress!, bytes.baseAddress! + Int(same), count) == 0 {
                same += Int64(count)
                continue
            }
            var first = 0
            while piece[first] == bytes[Int(same) + first] { first += 1 }
            same += Int64(first)
            var place = offset + same
            while place < end {
                let count = try read(at: place, end - place)
                guard piece[..<count].allSatisfy({ $0 == 0 }) else { return nil }
                place += Int64(count)
            }
            guard ftruncate(descriptor, off_t(offset + same)) == 0 else { throw Failure(code: errno, isDisk: true) }
            return same
        }
        return same
    }

    /// Forgets what memory still holds of the file, so that the next read asks the disk.
    static func forget(_ descriptor: Int32, size: Int64) {
        guard size > 0, let map = mmap(nil, Int(size), PROT_READ, MAP_SHARED, descriptor, 0), map != MAP_FAILED else {
            return
        }
        msync(map, Int(size), MS_INVALIDATE | MS_SYNC)
        munmap(map, Int(size))
    }

    static func digest(
        _ descriptor: Int32, isDisk: Bool, progress: (Int64) -> Void = { _ in }
    ) throws -> (sha: String, size: Int64) {
        var hash = SHA256()
        var size: Int64 = 0
        try read(descriptor, isDisk: isDisk) { bytes in
            hash.update(bufferPointer: bytes)
            size += Int64(bytes.count)
            progress(Int64(bytes.count))
        }
        return (ArchiveManifest.text(hash.finalize()), size)
    }

    /// How exFAT and FAT32 keep a link: a file of this size that starts like this. A common
    /// file that looks the same comes back as a link.
    static let linkFileSize = 1067
    static func looksLikeLink(_ descriptor: Int32) -> Bool {
        var start = [UInt8](repeating: 0, count: 5)
        return pread(descriptor, &start, 5, 0) != 5 || start == Array("XSym\n".utf8)
    }

    /// Runs `body` without macOS noting that what it reads was opened.
    static func leavingAccessDates<T>(_ body: () throws -> T) rethrows -> T {
        let policy = getiopolicy_np(IOPOL_TYPE_VFS_ATIME_UPDATES, IOPOL_SCOPE_THREAD)
        setiopolicy_np(IOPOL_TYPE_VFS_ATIME_UPDATES, IOPOL_SCOPE_THREAD, IOPOL_ATIME_UPDATES_OFF)
        defer { setiopolicy_np(IOPOL_TYPE_VFS_ATIME_UPDATES, IOPOL_SCOPE_THREAD, max(policy, 0)) }
        return try body()
    }

    // MARK: - Links

    /// Where it points, as raw bytes: it may not be text.
    static func target(_ name: [CChar], in directory: Int32) -> [CChar]? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let count = readlinkat(directory, name, &buffer, Int(PATH_MAX))
        return count >= 0 ? Array(buffer.prefix(count)) + [0] : nil
    }

    static func digest(ofTarget target: [CChar]) -> String {
        ArchiveManifest.text(SHA256.hash(data: Data(target.dropLast().map { UInt8(bitPattern: $0) })))
    }

    // MARK: - Attributes

    /// Kept by macOS for itself, and refused or meaningless anywhere else.
    private static let ownBySystem: Set<String> = [
        "com.apple.provenance", "com.apple.macl", "com.apple.lastuseddate#PS", "com.apple.rootless",
    ]

    /// `nil` when they cannot be listed.
    static func attributes(_ descriptor: Int32) -> [String]? {
        let size = flistxattr(descriptor, nil, 0, 0)
        if size < 0 { return errno == ENOTSUP ? [] : nil }
        guard size > 0 else { return [] }
        var buffer = [UInt8](repeating: 0, count: size + 1024)
        let count = buffer.withUnsafeMutableBytes {
            flistxattr(descriptor, $0.bindMemory(to: CChar.self).baseAddress, $0.count, 0)
        }
        guard count >= 0 else { return nil }
        return buffer.prefix(count).split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
    }

    /// Finder tags, comments, icons and the like. How many could not be kept.
    static func copyAttributes(from source: Int32, to copy: Int32) -> Int {
        guard let names = attributes(source) else { return 1 }
        var lost = 0
        for name in names where name != XATTR_RESOURCEFORK_NAME && !ownBySystem.contains(name) {
            let size = fgetxattr(source, name, nil, 0, 0, 0)
            var value = [UInt8](repeating: 0, count: max(size, 0))
            guard size >= 0, fgetxattr(source, name, &value, size, 0, 0) == size,
                fsetxattr(copy, name, value, size, 0, 0) == 0
            else {
                // The mark of a download, which the system may not let anyone write.
                if name != "com.apple.quarantine" { lost += 1 }
                continue
            }
        }
        return lost
    }

    /// Content old files keep apart from the data. 0 when there is none, `nil` when it
    /// cannot be told.
    static func forkSize(_ descriptor: Int32) -> Int? {
        let size = fgetxattr(descriptor, XATTR_RESOURCEFORK_NAME, nil, 0, 0, 0)
        if size >= 0 { return size }
        return [ENOATTR, ENOTSUP, EPERM, EINVAL].contains(errno) ? 0 : nil
    }

    /// Reads the fork, writing it to `copy` when there is one.
    static func forkDigest(_ descriptor: Int32, isDisk: Bool, copyingTo copy: Int32? = nil) throws -> String? {
        guard let size = forkSize(descriptor) else { throw Failure(code: errno, isDisk: isDisk) }
        guard size > 0 else { return nil }
        var hash = SHA256()
        var buffer = [UInt8](repeating: 0, count: 1 << 20)
        var offset = 0
        while offset < size {
            try Task.checkCancellation()
            let wanted = min(buffer.count, size - offset)
            let count = fgetxattr(descriptor, XATTR_RESOURCEFORK_NAME, &buffer, wanted, UInt32(offset), 0)
            guard count > 0 else { throw Failure(code: count < 0 ? errno : EIO, isDisk: isDisk) }
            hash.update(data: buffer.prefix(count))
            if let copy, fsetxattr(copy, XATTR_RESOURCEFORK_NAME, buffer, count, UInt32(offset), 0) != 0 {
                throw Failure(code: errno, isDisk: true)
            }
            offset += count
        }
        return ArchiveManifest.text(hash.finalize())
    }

    /// What `copy` has of the fork is the start of the one in `original`, or nothing but
    /// zeros from where it differs.
    static func hasStartOfFork(_ copy: Int32, of original: Int32) throws -> Bool {
        guard let there = forkSize(copy) else { throw Failure(code: errno, isDisk: true) }
        guard let size = forkSize(original) else { throw Failure(code: errno, isDisk: false) }
        guard there <= size else { return false }
        func read(_ descriptor: Int32, at offset: Int, isDisk: Bool) throws -> ArraySlice<UInt8> {
            var buffer = [UInt8](repeating: 0, count: min(1 << 20, there - offset))
            let count = fgetxattr(descriptor, XATTR_RESOURCEFORK_NAME, &buffer, buffer.count, UInt32(offset), 0)
            guard count > 0 else { throw Failure(code: count < 0 ? errno : EIO, isDisk: isDisk) }
            return buffer[..<count]
        }
        var offset = 0
        var isSame = true
        while offset < there {
            try Task.checkCancellation()
            let mine = try read(copy, at: offset, isDisk: true)
            let theirs = try read(original, at: offset, isDisk: false)
            let count = min(mine.count, theirs.count)
            var rest = mine[..<count]
            if isSame, rest != theirs[..<count] {
                isSame = false
                rest = rest[(zip(rest, theirs).enumerated().first { $1.0 != $1.1 }?.offset ?? 0)...]
            }
            if !isSame, !rest.allSatisfy({ $0 == 0 }) { return false }
            offset += count
        }
        return true
    }

    /// Dates and permissions. What the disk does not keep is not worth a warning:
    /// the manifest has the date.
    static func copyDates(of info: stat, to copy: Int32) {
        // First: it pulls the date of creation back when that one is later.
        _ = futimens(copy, [info.st_atimespec, info.st_mtimespec])
        // The person keeps being able to open and change what is theirs.
        let own = OpenFolder.isDirectory(info) ? S_IRWXU : S_IRUSR | S_IWUSR
        _ = fchmod(copy, info.st_mode & (S_IRWXU | S_IRWXG | S_IRWXO) | own)
        if info.st_flags & UInt32(UF_HIDDEN) != 0 { _ = fchflags(copy, UInt32(UF_HIDDEN)) }
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.commonattr = attrgroup_t(ATTR_CMN_CRTIME)
        var created = info.st_birthtimespec
        _ = fsetattrlist(copy, &list, &created, MemoryLayout<timespec>.size, 0)
    }
}
