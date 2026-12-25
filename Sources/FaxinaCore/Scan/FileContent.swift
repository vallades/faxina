import CryptoKit
import Darwin
import Foundation

/// Reads the bytes of files the scan found, and nothing else. The caller turns
/// iCloud downloads off.
enum FileContent {
    enum Failure: Error, LocalizedError {
        case unreadable(String)

        var errorDescription: String? {
            switch self {
            case .unreadable(let path): "Não foi possível ler, ou mudou durante a leitura: \(path)"
            }
        }
    }

    private static let chunk = 1 << 20
    private static let sampled = 64 * 1024

    /// Digest of the first and last bytes, enough to tell most files apart.
    static func sample(of file: FoundFile) throws -> SHA256.Digest {
        try reading(file) { descriptor, buffer in
            var hash = SHA256()
            for offset in [0, max(0, file.length - Int64(sampled))] {
                let count = Int(min(Int64(sampled), file.length - offset))
                hash.update(bufferPointer: try fill(buffer, count, from: descriptor, at: offset, file))
            }
            return hash.finalize()
        }
    }

    static func digest(of file: FoundFile) throws -> SHA256.Digest {
        try reading(file) { descriptor, buffer in
            var hash = SHA256()
            try forEachChunk(of: file) { offset, count in
                hash.update(bufferPointer: try fill(buffer, count, from: descriptor, at: offset, file))
                return true
            }
            return hash.finalize()
        }
    }

    /// Byte by byte, so that nothing rests on a digest from an earlier moment.
    static func isEqual(_ one: FoundFile, _ other: FoundFile) throws -> Bool {
        guard one.length == other.length else { return false }
        return try reading(one) { first, firstBuffer in
            try reading(other) { second, secondBuffer in
                var equal = true
                try forEachChunk(of: one) { offset, count in
                    let mine = try fill(firstBuffer, count, from: first, at: offset, one)
                    let its = try fill(secondBuffer, count, from: second, at: offset, other)
                    equal = memcmp(mine.baseAddress!, its.baseAddress!, count) == 0
                    return equal
                }
                return equal
            }
        }
    }

    private static func forEachChunk(of file: FoundFile, _ body: (Int64, Int) throws -> Bool) throws {
        var offset: Int64 = 0
        while offset < file.length {
            try Task.checkCancellation()
            let count = Int(min(Int64(chunk), file.length - offset))
            guard try body(offset, count) else { return }
            offset += Int64(count)
        }
    }

    /// Opens through no link, and only while it is the file the scan saw, before and
    /// after `body`.
    private static func reading<T>(
        _ file: FoundFile, _ body: (Int32, UnsafeMutableRawBufferPointer) throws -> T
    ) throws -> T {
        let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw Failure.unreadable(file.path) }
        defer { close(descriptor) }
        func check() throws {
            var info = stat()
            guard fstat(descriptor, &info) == 0, file.matches(info), !hasResourceFork(descriptor) else {
                throw Failure.unreadable(file.path)
            }
        }
        try check()
        // Reading gigabytes must not push everything else out of memory.
        _ = fcntl(descriptor, F_NOCACHE, 1)
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: chunk, alignment: Int(getpagesize()))
        defer { buffer.deallocate() }
        let value = try body(descriptor, buffer)
        try check()
        return value
    }

    /// Content kept outside the data, which the comparison would not see. Not being
    /// able to tell counts as having it.
    private static func hasResourceFork(_ descriptor: Int32) -> Bool {
        let size = fgetxattr(descriptor, XATTR_RESOURCEFORK_NAME, nil, 0, 0, 0)
        return size > 0 || (size < 0 && errno != ENOATTR && errno != ENOTSUP)
    }

    private static func fill(
        _ buffer: UnsafeMutableRawBufferPointer, _ count: Int, from descriptor: Int32, at offset: Int64,
        _ file: FoundFile
    ) throws -> UnsafeRawBufferPointer {
        var filled = 0
        while filled < count {
            let read = pread(
                descriptor, buffer.baseAddress! + filled, count - filled, off_t(offset) + off_t(filled))
            if read < 0, errno == EINTR { continue }
            guard read > 0 else { throw Failure.unreadable(file.path) }
            filled += read
        }
        return UnsafeRawBufferPointer(rebasing: buffer[..<count])
    }
}
