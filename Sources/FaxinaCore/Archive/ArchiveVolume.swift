import Darwin
import DiskArbitration
import Foundation

/// The disk an archive goes to, as macOS describes it at one moment.
public struct ArchiveVolume: Sendable, Equatable {
    /// Where it is mounted.
    public var path: String
    public var name: String
    /// As the kernel names it: "apfs", "hfs", "exfat", "msdos".
    public var format: String
    public var uuid: String?
    public var device: UInt64
    public var blockSize: Int64
    public var free: Int64
    public var largestFile: Int64?
    public var isReadOnly: Bool
    public var isLocal: Bool
    /// Not the disk that comes inside the Mac.
    public var isExternal: Bool
    /// A file that poses as a disk, and lives on some other one.
    public var isDiskImage: Bool
    public var keepsLinks: Bool

    public init(
        path: String, name: String, format: String, uuid: String?, device: UInt64, blockSize: Int64, free: Int64,
        largestFile: Int64? = nil, isReadOnly: Bool = false, isLocal: Bool = true, isExternal: Bool = true,
        isDiskImage: Bool = false, keepsLinks: Bool = true
    ) {
        self.path = path
        self.name = name
        self.format = format
        self.uuid = uuid
        self.device = device
        self.blockSize = blockSize
        self.free = free
        self.largestFile = largestFile
        self.isReadOnly = isReadOnly
        self.isLocal = isLocal
        self.isExternal = isExternal
        self.isDiskImage = isDiskImage
        self.keepsLinks = keepsLinks
    }

    /// The ones the copy was tried on. Any other is refused: what it loses is unknown.
    static let knownFormats: Set<String> = ["apfs", "hfs", "exfat", "msdos"]

    public var formatName: String {
        switch format {
        case "apfs": "APFS"
        case "hfs": "Mac OS Expandido"
        case "exfat": "exFAT"
        case "msdos": "FAT32"
        default: format
        }
    }

    /// The others keep attributes in a `._` file beside each one, and refuse the part
    /// of old files known as the resource fork.
    var isNative: Bool { ["apfs", "hfs"].contains(format) }

    /// The same disk, still mounted since `other` was read.
    func isSame(as other: ArchiveVolume) -> Bool {
        path == other.path && device == other.device && uuid == other.uuid && format == other.format
    }

    /// Of the disk where `path` is now.
    static func uuid(of path: String) -> String? {
        try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
    }

    /// Of the disk that holds an open folder: a path may lead somewhere else by the time
    /// it is used. `nil` when macOS does not say enough to trust it.
    public static func read(_ folder: Int32) -> ArchiveVolume? {
        var system = statfs()
        var opened = stat()
        guard fstatfs(folder, &system) == 0, fstat(folder, &opened) == 0 else { return nil }
        let mount = text(&system.f_mntonname, Int(MAXPATHLEN))
        let source = text(&system.f_mntfromname, Int(MAXPATHLEN))
        let format = text(&system.f_fstypename, Int(MFSTYPENAMELEN))
        guard case .success(let info) = SafetyFS.stat(mount),
            info.id.device == UInt64(truncatingIfNeeded: opened.st_dev)
        else { return nil }

        let keys: Set<URLResourceKey> = [
            .volumeNameKey, .volumeUUIDStringKey, .volumeMaximumFileSizeKey, .volumeSupportsSymbolicLinksKey,
        ]
        guard let values = try? URL(fileURLWithPath: mount, isDirectory: true).resourceValues(forKeys: keys) else {
            return nil
        }
        let isLocal = system.f_flags & UInt32(MNT_LOCAL) != 0
        let hardware = isLocal ? Hardware(source) : nil
        return ArchiveVolume(
            path: mount, name: values.volumeName ?? (mount as NSString).lastPathComponent, format: format,
            uuid: values.volumeUUIDString, device: info.id.device, blockSize: Int64(system.f_bsize),
            free: Int64(clamping: system.f_bavail.multipliedReportingOverflow(by: UInt64(system.f_bsize)).partialValue),
            largestFile: values.volumeMaximumFileSize.map(Int64.init),
            isReadOnly: system.f_flags & UInt32(MNT_RDONLY) != 0, isLocal: isLocal,
            isExternal: hardware?.isExternal ?? false, isDiskImage: hardware?.isVirtual ?? false,
            keepsLinks: values.volumeSupportsSymbolicLinks ?? false)
    }

    private struct Hardware {
        var isExternal: Bool
        var isVirtual: Bool

        /// `source`: "/dev/disk4s1".
        init?(_ source: String) {
            guard source.hasPrefix("/dev/"), let session = DASessionCreate(nil),
                let disk = DADiskCreateFromBSDName(nil, session, source),
                let description = DADiskCopyDescription(disk) as? [String: Any],
                // Without it there is no telling a disk from something that acts as one.
                let connection = description[kDADiskDescriptionDeviceProtocolKey as String] as? String
            else { return nil }
            isVirtual = connection == "Virtual Interface"
            // Not saying counts as being the one of the Mac.
            let isInternal = description[kDADiskDescriptionDeviceInternalKey as String] as? Bool ?? true
            // The card reader of the Mac is internal, the card is not.
            let isRemovable = description[kDADiskDescriptionMediaRemovableKey as String] as? Bool ?? false
            isExternal = !isVirtual && (!isInternal || isRemovable)
        }
    }

    private static func text<T>(_ field: inout T, _ length: Int) -> String {
        withUnsafeBytes(of: &field) { bytes in
            String(decoding: bytes.prefix(length).prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}
