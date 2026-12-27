import Darwin
import Foundation

/// What the meter needs to know about one entry, as returned by the kernel.
struct EntryAttributes {
    var name = ""
    var device: Int32 = 0
    var type: UInt32 = 0
    var fileID: UInt64 = 0
    var allocated: Int64 = 0
    var linkCount: UInt32 = 1
    /// Bytes of the data stream that no other file or snapshot holds.
    var privateSize: Int64 = 0
    var cloneID: UInt64 = 0
    var extendedFlags: UInt64 = 0
    var error: UInt32 = 0
    /// Another volume is, or would be, mounted on this folder.
    var isMountPoint = false

    /// Some of its blocks are also of another file. The clone id tells nothing: every file has
    /// one. Nor does the private size alone: it leaves out what was not written to the disk yet.
    var sharesBlocks: Bool {
        extendedFlags & UInt64(EF_MAY_SHARE_BLOCKS) != 0 && privateSize < allocated
    }

    var isDirectory: Bool { type == VDIR.rawValue }
}

/// `getattrlistbulk(2)` / `getattrlist(2)`: names and attributes of many entries per
/// system call, without opening or stat-ing each file.
enum AttributeReader {
    static let options = UInt64(FSOPT_ATTR_CMN_EXTENDED | FSOPT_NOFOLLOW)

    static func request() -> attrlist {
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.commonattr =
            attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
            | attrgroup_t(ATTR_CMN_ERROR) | attrgroup_t(ATTR_CMN_NAME)
            | attrgroup_t(ATTR_CMN_DEVID) | attrgroup_t(ATTR_CMN_OBJTYPE)
            | attrgroup_t(ATTR_CMN_FILEID)
        list.dirattr = attrgroup_t(ATTR_DIR_MOUNTSTATUS) | attrgroup_t(ATTR_DIR_ALLOCSIZE)
        list.fileattr = attrgroup_t(ATTR_FILE_LINKCOUNT) | attrgroup_t(ATTR_FILE_ALLOCSIZE)
        // With FSOPT_ATTR_CMN_EXTENDED, `forkattr` selects the ATTR_CMNEXT_* group.
        list.forkattr =
            attrgroup_t(ATTR_CMNEXT_PRIVATESIZE) | attrgroup_t(ATTR_CMNEXT_CLONEID)
            | attrgroup_t(ATTR_CMNEXT_EXT_FLAGS)
        return list
    }

    /// Decodes one record: length, returned-attributes bitmap, then only the attributes
    /// present, in bit order, 4-byte aligned.
    static func parse(_ record: UnsafeRawPointer) -> EntryAttributes {
        var cursor = record + MemoryLayout<UInt32>.size
        func take<T>(_: T.Type) -> T {
            let value = cursor.loadUnaligned(as: T.self)
            cursor += (MemoryLayout<T>.size + 3) & ~3
            return value
        }
        let returned = take(attribute_set_t.self)
        var entry = EntryAttributes()
        if returned.commonattr & attrgroup_t(ATTR_CMN_ERROR) != 0 { entry.error = take(UInt32.self) }
        if returned.commonattr & attrgroup_t(ATTR_CMN_NAME) != 0 {
            let start = cursor
            let reference = take(attrreference_t.self)
            let bytes = start + Int(reference.attr_dataoffset)
            entry.name = String(cString: bytes.assumingMemoryBound(to: CChar.self))
        }
        if returned.commonattr & attrgroup_t(ATTR_CMN_DEVID) != 0 { entry.device = take(Int32.self) }
        if returned.commonattr & attrgroup_t(ATTR_CMN_OBJTYPE) != 0 { entry.type = take(UInt32.self) }
        if returned.commonattr & attrgroup_t(ATTR_CMN_FILEID) != 0 { entry.fileID = take(UInt64.self) }
        if returned.dirattr & attrgroup_t(ATTR_DIR_MOUNTSTATUS) != 0 { entry.isMountPoint = take(UInt32.self) != 0 }
        if returned.dirattr & attrgroup_t(ATTR_DIR_ALLOCSIZE) != 0 { entry.allocated = take(Int64.self) }
        if returned.fileattr & attrgroup_t(ATTR_FILE_LINKCOUNT) != 0 { entry.linkCount = take(UInt32.self) }
        if returned.fileattr & attrgroup_t(ATTR_FILE_ALLOCSIZE) != 0 { entry.allocated = take(Int64.self) }
        if returned.forkattr & attrgroup_t(ATTR_CMNEXT_PRIVATESIZE) != 0 { entry.privateSize = take(Int64.self) }
        if returned.forkattr & attrgroup_t(ATTR_CMNEXT_CLONEID) != 0 { entry.cloneID = take(UInt64.self) }
        if returned.forkattr & attrgroup_t(ATTR_CMNEXT_EXT_FLAGS) != 0 { entry.extendedFlags = take(UInt64.self) }
        return entry
    }

    /// Attributes of a single path, never following a final symlink. `nil` sets `errno`.
    static func attributes(of path: UnsafePointer<CChar>) -> EntryAttributes? {
        var list = request()
        // ATTR_CMN_ERROR is only meaningful for bulk calls.
        list.commonattr &= ~attrgroup_t(ATTR_CMN_ERROR)
        var buffer = [UInt8](repeating: 0, count: 4096)
        return buffer.withUnsafeMutableBytes { raw -> EntryAttributes? in
            let status = getattrlist(path, &list, raw.baseAddress!, raw.count, UInt32(options))
            return status == 0 ? parse(raw.baseAddress!) : nil
        }
    }

    /// Calls `body` for every entry of an open directory. Returns `false` if the listing failed.
    static func forEachEntry(
        of descriptor: Int32, buffer: UnsafeMutableRawBufferPointer,
        _ body: (EntryAttributes) -> Void
    ) -> Bool {
        var list = request()
        while true {
            let count = getattrlistbulk(descriptor, &list, buffer.baseAddress!, buffer.count, options)
            if count == 0 { return true }
            if count < 0 {
                if errno == EINTR { continue }
                return false
            }
            var record = UnsafeRawPointer(buffer.baseAddress!)
            for _ in 0..<count {
                body(parse(record))
                record += Int(record.loadUnaligned(as: UInt32.self))
            }
        }
    }
}
