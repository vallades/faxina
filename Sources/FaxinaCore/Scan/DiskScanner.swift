import Darwin
import Foundation

/// Total and free space of a disk, as the Finder counts them.
public struct DiskSpace: Sendable, Equatable {
    public var total: Int64
    /// Includes what macOS frees by itself when needed.
    public var free: Int64

    public init(total: Int64, free: Int64) {
        self.total = total
        self.free = min(max(free, 0), total)
    }

    public var used: Int64 { total - free }

    /// `nil` when the system does not say.
    public static func read(at url: URL) -> DiskSpace? {
        // A new URL: the old one remembers the values it had.
        let values = try? URL(fileURLWithPath: url.path).resourceValues(
            forKeys: [
                .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey, .volumeTotalCapacityKey,
            ])
        guard let free = values?.volumeAvailableCapacityForImportantUsage, let total = values?.volumeTotalCapacity,
            total > 0
        else { return nil }
        // Some disks answer zero to the first question without being full.
        return DiskSpace(total: Int64(total), free: max(free, Int64(values?.volumeAvailableCapacity ?? 0)))
    }
}

public enum DiskCategory: String, CaseIterable, Sendable {
    case videos, projects, applications, photosAndDocuments, other
}

/// What takes space in the home folder and in Applications.
public struct DiskUsage: Sendable, Equatable {
    public enum Status: Sendable, Equatable {
        case read
        /// Protected in the settings.
        case protected
        /// Not even tried: without Full Disk Access, macOS would ask about each kind of data.
        case needsAccess
        case unreadable
    }

    public struct Folder: Sendable, Equatable {
        public var path: String
        public var name: String
        /// With everything inside. Shared blocks count once, in the first folder that had them.
        public var size: Int64
        /// Taken by the files directly in it.
        public var files: Int64
        /// Taken by the folders too small to be listed.
        public var smaller: Int64
        /// Positions in `folders`, largest first.
        public var children: [Int]
        /// Shown by the Finder as one file.
        public var isPackage: Bool
        public var status: Status
    }

    /// The first is the home folder, with Applications among its children. A flat list,
    /// because folders may be nested without limit.
    public var folders: [Folder]
    public var categories: [DiskCategory: Int64]
    /// Folders that could not be listed.
    public var unreadable: Int
    /// Some places were left out for lack of Full Disk Access.
    public var limited: Bool

    public var measured: Int64 { folders[0].size }

    /// What is in use and was not measured: macOS, other users, what could not be read.
    public func rest(of space: DiskSpace) -> Int64 { max(space.used - measured, 0) }
}

public enum DiskScanError: Error, Equatable, LocalizedError {
    case homeUnreadable
    case homeProtected

    public var errorDescription: String? {
        switch self {
        case .homeUnreadable: "Não foi possível ler a sua pasta pessoal."
        case .homeProtected: "A sua pasta pessoal está protegida nos Ajustes, então nada foi medido."
        }
    }
}

/// Measures the home folder and Applications. Read only: this type cannot remove
/// anything, and what it finds is never offered for removal.
public struct DiskScanner: Sendable {
    let config: Config
    let home: URL
    let applications: URL
    /// Smaller folders are only added up.
    let minimumSize: Int64

    public init(config: Config, home: URL, applications: URL, minimumSize: Int64 = 1_000_000) {
        self.config = config
        self.home = home
        self.applications = applications
        self.minimumSize = minimumSize
    }

    /// Throws `CancellationError` when the task is cancelled.
    public func scan(progress: (@Sendable (String) -> Void)? = nil) throws -> DiskUsage {
        try Remover.withoutDownloads {
            var walk = try Walk(self, progress: progress)
            try walk.run()
            return walk.usage()
        }
    }

    /// macOS shows no question for these folders: they are open only to who has Full
    /// Disk Access. Two of them, because one may be missing, a link or protected.
    static func hasFullAccess(home: [String], _ exclusions: FileExclusions) -> Bool {
        [[".Trash"], ["Library", "Application Support", "com.apple.TCC"]].contains { place in
            guard !exclusions.isProtected(downTo: home + place) else { return false }
            let descriptor = open(
                SafetyFS.join(home + place), O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
            guard descriptor >= 0 else { return false }
            close(descriptor)
            return true
        }
    }
}

/// Libraries of Apple's media apps, each behind a question of its own.
private let mediaLibraries: Set<String> = ["photoslibrary", "photolibrary", "aplibrary", "musiclibrary", "tvlibrary"]

private let packageCategories: [String: DiskCategory] = [
    "app": .applications,
    "fcpbundle": .videos, "imovielibrary": .videos, "theater": .videos, "tvlibrary": .videos,
    "dvdmedia": .videos, "dvdproj": .videos,
    "photoslibrary": .photosAndDocuments, "photolibrary": .photosAndDocuments, "aplibrary": .photosAndDocuments,
    "lrdata": .photosAndDocuments, "pages": .photosAndDocuments, "numbers": .photosAndDocuments,
    "key": .photosAndDocuments, "rtfd": .photosAndDocuments, "scriv": .photosAndDocuments,
]

private struct Walk {
    struct Node {
        var parent: Int
        var name: String
        /// Only when it is not the parent's path and `name`.
        var path: String?
        /// Of what is directly in it, or anywhere inside a package.
        var own: Int64 = 0
        var isPackage = false
        var status = DiskUsage.Status.read
    }

    struct Pending {
        var node: Int
        /// Below the home folder or Applications.
        var relative: String
        var base: Base
        /// Already known for everything inside.
        var category: DiskCategory?
    }

    enum Base { case home, applications }

    let scanner: DiskScanner
    let progress: (@Sendable (String) -> Void)?
    let exclusions: FileExclusions
    let home: [String]
    let applications: [String]
    let fullAccess: Bool
    /// The folders of projects chosen in the settings.
    let projects: Set<SafetyFS.ID>
    let meter = RealSizeMeter()
    var visited = Set<SafetyFS.ID>()

    /// A folder always comes after the one it is in.
    var nodes: [Node]
    var categories: [DiskCategory: Int64] = [:]
    var unreadable = 0
    var kinds: [String: DiskCategory] = [:]

    init(_ scanner: DiskScanner, progress: (@Sendable (String) -> Void)?) throws {
        self.scanner = scanner
        self.progress = progress
        exclusions = FileExclusions(protectedPaths: scanner.config.protectedPaths, home: scanner.home)
        home = exclusions.home
        applications = SafetyFS.canonical(SafetyFS.split(scanner.applications.path))
        guard !exclusions.isProtected(downTo: home) else { throw DiskScanError.homeProtected }
        fullAccess = DiskScanner.hasFullAccess(home: home, exclusions)
        projects = Set(scanner.config.roots.compactMap { try? SafetyFS.stat($0).get().id })
        nodes = [Node(parent: 0, name: home.last ?? "", path: SafetyFS.join(home))]
    }

    mutating func run() throws {
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC
        let homeRoot = open(SafetyFS.join(home), flags)
        var homeInfo = stat()
        guard homeRoot >= 0 else { throw DiskScanError.homeUnreadable }
        defer { close(homeRoot) }
        guard fstat(homeRoot, &homeInfo) == 0 else { throw DiskScanError.homeUnreadable }

        var pending = [Pending(node: 0, relative: "", base: .home)]
        let applicationsRoot = open(SafetyFS.join(applications), flags)
        defer { if applicationsRoot >= 0 { close(applicationsRoot) } }
        var applicationsInfo = stat()
        if applicationsRoot >= 0, fstat(applicationsRoot, &applicationsInfo) == 0,
            // On another disk it does not take space from this one.
            applicationsInfo.st_dev == homeInfo.st_dev
        {
            var node = Node(parent: 0, name: applications.last ?? "", path: SafetyFS.join(applications))
            if exclusions.isProtected(downTo: applications) { node.status = .protected }
            nodes.append(node)
            if node.status == .read {
                pending.append(Pending(node: 1, relative: "", base: .applications, category: .applications))
            }
        }

        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 256 * 1024, alignment: 8)
        defer { buffer.deallocate() }
        while let folder = pending.popLast() {
            try Task.checkCancellation()
            let root = folder.base == .home ? homeRoot : applicationsRoot
            let descriptor = folder.relative.isEmpty ? root : RealSizeMeter.openDirectory(folder.relative, under: root)
            guard descriptor >= 0 else {
                // Removed meanwhile, as caches are all the time.
                if errno != ENOENT { fail(folder) }
                continue
            }
            defer { if descriptor != root { close(descriptor) } }
            var info = stat()
            guard fstat(descriptor, &info) == 0 else {
                fail(folder)
                continue
            }
            // Another disk mounted here, or something that is only in iCloud.
            guard info.st_dev == homeInfo.st_dev, info.st_flags & UInt32(SF_DATALESS) == 0 else { continue }
            let id = SafetyFS.ID(device: UInt64(truncatingIfNeeded: info.st_dev), inode: UInt64(info.st_ino))
            // A protected folder may have taken this name meanwhile.
            guard !exclusions.isProtected(id: id), visited.insert(id).inserted else { continue }
            if visited.count.isMultiple(of: 500) { progress?(path(of: folder)) }
            list(folder, descriptor, device: info.st_dev, buffer: buffer, into: &pending)
        }
    }

    private mutating func list(
        _ folder: Pending, _ descriptor: Int32, device: Int32, buffer: UnsafeMutableRawBufferPointer,
        into pending: inout [Pending]
    ) {
        var folders: [EntryAttributes] = []
        var sizes: [DiskCategory: Int64] = [:]
        var isRepository = false
        let listed = AttributeReader.forEachEntry(of: descriptor, buffer: buffer) { entry in
            if entry.error != 0 {
                unreadable += 1
                return
            }
            if entry.name == ".git" { isRepository = true }
            if entry.isDirectory {
                // Not even opened: it may be a server that does not answer.
                if !entry.isMountPoint { folders.append(entry) }
            } else if !exclusions.isProtected(id: Self.id(entry, device)) {
                let size = meter.claim(entry, in: descriptor, name: entry.name)
                if size > 0 { sizes[folder.category ?? kind(of: entry.name), default: 0] += size }
            }
        }
        if !listed { fail(folder) }

        // The home folder may be a repository of settings: that says nothing about the rest.
        let isHome = folder.base == .home && folder.relative.isEmpty
        let category = folder.category ?? (isRepository && !isHome ? .projects : nil)
        for (kind, size) in sizes {
            categories[category ?? kind, default: 0] += size
            nodes[folder.node].own += size
        }
        for entry in folders {
            add(entry, in: folder, isHome: isHome, category: category, device: device, to: &pending)
        }
    }

    private mutating func add(
        _ entry: EntryAttributes, in folder: Pending, isHome: Bool, category: DiskCategory?, device: Int32,
        to pending: inout [Pending]
    ) {
        let relative = folder.relative.isEmpty ? entry.name : folder.relative + "/" + entry.name
        let id = Self.id(entry, device)
        let kind = Self.fileExtension(entry.name)
        let isPackage = FileExclusions.packageExtensions.contains(kind)
        let isLibrary = isHome && entry.name.lowercased() == "library"
        let isTrash = isHome && entry.name == ".Trash"

        var status = DiskUsage.Status.read
        if exclusions.isProtected(name: entry.name, id: id, { components(of: folder) + [entry.name] }) {
            status = .protected
        } else if !fullAccess, isLibrary || isTrash || mediaLibraries.contains(kind) {
            status = .needsAccess
        }

        let insidePackage = nodes[folder.node].isPackage
        var node = folder.node
        if !insidePackage || status != .read {
            node = nodes.count
            nodes.append(
                Node(
                    parent: folder.node, name: entry.name,
                    path: insidePackage ? SafetyFS.join(components(of: folder) + [entry.name]) : nil,
                    isPackage: isPackage, status: status))
        }
        guard status == .read else { return }

        var inside = category
        if projects.contains(id) {
            inside = .projects
        } else if inside == nil {
            if isLibrary {
                inside = .other
            } else if isHome, entry.name == "Applications" {
                inside = .applications
            } else if let known = packageCategories[kind] {
                inside = known
            } else if entry.name.hasPrefix(".") {
                inside = .other
            }
        }
        nodes[node].own += entry.allocated
        if entry.allocated > 0 { categories[inside ?? .other, default: 0] += entry.allocated }
        pending.append(Pending(node: node, relative: relative, base: folder.base, category: inside))
    }

    private mutating func fail(_ folder: Pending) {
        unreadable += 1
        // Part of a package that was read is still shown with what it has.
        if !nodes[folder.node].isPackage { nodes[folder.node].status = .unreadable }
    }

    private static func id(_ entry: EntryAttributes, _ device: Int32) -> SafetyFS.ID {
        SafetyFS.ID(device: UInt64(truncatingIfNeeded: device), inode: entry.fileID)
    }

    private func components(of folder: Pending) -> [String] {
        (folder.base == .home ? home : applications) + folder.relative.split(separator: "/").map(String.init)
    }

    private func path(of folder: Pending) -> String { SafetyFS.join(components(of: folder)) }

    private static func fileExtension(_ name: String) -> String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        return name[name.index(after: dot)...].lowercased()
    }

    /// Asking the system about each file would be slow: once per extension is enough.
    private mutating func kind(of name: String) -> DiskCategory {
        let ending = Self.fileExtension(name)
        if let known = kinds[ending] { return known }
        let category: DiskCategory =
            switch FileKind.of("x." + ending) {
            case .video: .videos
            case .image, .document: .photosAndDocuments
            case .audio, .archive, .installer, .other: .other
            }
        kinds[ending] = category
        return category
    }

    // MARK: - Result

    func usage() -> DiskUsage {
        var totals = nodes.map(\.own)
        for index in nodes.indices.dropFirst().reversed() { totals[nodes[index].parent] += totals[index] }

        var position = [Int?](repeating: nil, count: nodes.count)
        var folders: [DiskUsage.Folder] = []
        for (index, node) in nodes.enumerated() {
            let parent = index == 0 ? nil : position[node.parent]
            if index > 0 {
                guard let parent else { continue }
                if node.status == .read, totals[index] < scanner.minimumSize {
                    folders[parent].smaller += totals[index]
                    continue
                }
                folders[parent].children.append(folders.count)
            }
            position[index] = folders.count
            let path = node.path ?? (parent.map { folders[$0].path } ?? "") + "/" + node.name
            folders.append(
                DiskUsage.Folder(
                    path: path, name: node.name, size: totals[index], files: node.own, smaller: 0, children: [],
                    isPackage: node.isPackage, status: node.status))
        }
        for index in folders.indices {
            folders[index].children = folders[index].children.sorted {
                let (one, other) = (folders[$0], folders[$1])
                return one.size != other.size ? one.size > other.size : one.name < other.name
            }
        }
        return DiskUsage(
            folders: folders, categories: categories, unreadable: unreadable,
            limited: nodes.contains { $0.status == .needsAccess })
    }
}
