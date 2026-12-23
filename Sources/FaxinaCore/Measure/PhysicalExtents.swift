import Darwin

/// A contiguous run of bytes on the device.
struct PhysicalExtent {
    var offset: Int64
    var length: Int64

    /// Where the data of `name` lives, from `fcntl(F_LOG2PHYS_EXT)`. Opens the file read
    /// only. Returns what could be mapped; empty for compressed or unreadable files.
    static func map(directory: Int32, name: String) -> [PhysicalExtent] {
        let descriptor = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return [] }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return [] }

        var extents: [PhysicalExtent] = []
        // `struct log2phys` is packed to 4 bytes: flags, contigbytes (in/out), devoffset (in/out).
        var query = [UInt8](repeating: 0, count: 20)
        var position: Int64 = 0
        while position < info.st_size {
            let next: (Int64, Int64)? = query.withUnsafeMutableBytes { raw in
                raw.storeBytes(of: Int64(info.st_size) - position, toByteOffset: 4, as: Int64.self)
                raw.storeBytes(of: position, toByteOffset: 12, as: Int64.self)
                guard fcntl(descriptor, F_LOG2PHYS_EXT, raw.baseAddress!) == 0 else { return nil }
                return (
                    raw.loadUnaligned(fromByteOffset: 4, as: Int64.self),
                    raw.loadUnaligned(fromByteOffset: 12, as: Int64.self))
            }
            guard let (length, offset) = next, length > 0 else { break }
            // A negative offset is a hole.
            if offset >= 0 { extents.append(PhysicalExtent(offset: offset, length: length)) }
            position += length
        }
        return extents
    }
}

/// Set of device blocks already counted, as a sparse bitmap (2 KiB per 64 MiB touched).
struct BlockSet {
    static let blockSize: Int64 = 4096
    private static let blocksPerChunk: Int64 = 16384
    private var chunks: [Int64: [UInt64]] = [:]

    /// Adds the extent and returns how many of its bytes (in whole blocks) were new.
    mutating func insert(_ extent: PhysicalExtent) -> Int64 {
        var block = extent.offset / Self.blockSize
        let end = (extent.offset + extent.length + Self.blockSize - 1) / Self.blockSize
        var added: Int64 = 0
        while block < end {
            let chunk = block / Self.blocksPerChunk
            let chunkEnd = min(end, (chunk + 1) * Self.blocksPerChunk)
            added += Self.set(
                Int(block % Self.blocksPerChunk)..<Int(chunkEnd - chunk * Self.blocksPerChunk),
                in: &chunks[chunk, default: [UInt64](repeating: 0, count: Int(Self.blocksPerChunk) / 64)])
            block = chunkEnd
        }
        return added * Self.blockSize
    }

    private static func set(_ bits: Range<Int>, in words: inout [UInt64]) -> Int64 {
        var added = 0
        var bit = bits.lowerBound
        while bit < bits.upperBound {
            let shift = bit % 64
            let width = min(64 - shift, bits.upperBound - bit)
            let mask = (width == 64 ? ~0 : (UInt64(1) << width) - 1) << shift
            added += (mask & ~words[bit / 64]).nonzeroBitCount
            words[bit / 64] |= mask
            bit += width
        }
        return Int64(added)
    }
}
