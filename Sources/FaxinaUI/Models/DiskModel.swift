import FaxinaCore
import Foundation
import Observation

/// What takes space, for Início and the disk map. There is nothing here to remove with.
@MainActor @Observable
public final class DiskModel {
    enum Phase: Equatable {
        case idle
        case scanning
        /// With the space at that moment: a newer one would not match the sizes.
        case results(DiskUsage, DiskSpace?, Date)
    }

    private(set) var phase: Phase = .idle
    private(set) var progress = ""
    /// Something was removed by Faxina after measuring.
    private(set) var isOutdated = false
    /// Now, known without measuring anything. `nil` when the system does not say.
    private(set) var space: DiskSpace?
    public var errorMessage: String?
    /// The folders entered in the map, from the whole disk to the one on screen.
    private(set) var trail: [Int] = [0]

    private let environment: AppEnvironment
    /// Changes whenever what is running stops mattering.
    private var generation = 0
    private var spaceReadAt: Date?
    private var stop: (() -> Void)?

    init(environment: AppEnvironment) {
        self.environment = environment
    }

    var usage: DiskUsage? {
        if case .results(let usage, _, _) = phase { usage } else { nil }
    }

    func noteRemoval() {
        isOutdated = true
        spaceReadAt = nil
    }

    /// For when nobody is looking: this question is most of what Faxina costs by then, and
    /// a disk does not fill in a minute. The window and the panel ask for themselves.
    func refreshSpace(now: Date = Date()) async {
        if space != nil, let spaceReadAt, (0..<Self.spaceInterval).contains(now.timeIntervalSince(spaceReadAt)) { return }
        await readSpace()
    }

    private static let spaceInterval: TimeInterval = 5 * 60 - 30

    func readSpace() async {
        spaceReadAt = Date()
        let read = environment.space
        let found = await Task.detached { read() }.value
        // Nothing to draw again when nothing changed.
        if found != space { space = found }
    }

    public func scan() async {
        stop?()
        generation += 1
        let run = generation
        phase = .scanning
        progress = ""
        errorMessage = nil
        trail = [0]
        isOutdated = false
        do {
            let config = try environment.scanConfig()
            let environment = environment
            let report: @Sendable (String) -> Void = { [weak self] path in
                Task { @MainActor in
                    guard let self, run == self.generation else { return }
                    self.progress = DisplayText.path(path)
                }
            }
            let task = Task.detached {
                try DiskScanner(config: config, home: environment.home, applications: environment.applications)
                    .scan(progress: report)
            }
            stop = { task.cancel() }
            let found = try await task.value
            await readSpace()
            guard run == generation else { return }
            phase = .results(found, space, Date())
        } catch {
            guard run == generation else { return }
            phase = .idle
            errorMessage = message(for: error)
        }
    }

    /// Forgets the results, or gives up waiting for them.
    public func reset() {
        stop?()
        generation += 1
        phase = .idle
        errorMessage = nil
        trail = [0]
    }

    // MARK: - Map

    /// The folder on screen.
    var current: DiskUsage.Folder? { usage.map { $0.folders[trail.last ?? 0] } }

    func enter(_ index: Int) {
        guard let usage, let last = trail.last, usage.folders[last].children.contains(index),
            Self.canEnter(usage.folders[index])
        else { return }
        trail.append(index)
    }

    /// `level` counts from the whole disk.
    func goBack(to level: Int) {
        guard trail.indices.contains(level) else { return }
        trail.removeSubrange((level + 1)...)
    }

    /// The Finder shows a package as one file, and a folder with only files has no map.
    nonisolated static func canEnter(_ folder: DiskUsage.Folder) -> Bool {
        folder.status == .read && !folder.isPackage && !folder.children.isEmpty
    }
}

/// One rectangle of the map, or one line beside it.
struct DiskBlock: Identifiable, Equatable {
    enum Kind: Equatable {
        case folder(Int)
        /// Directly in the folder on screen.
        case files
        /// Folders too small to be told apart.
        case smaller
        /// In use and not measured.
        case rest
    }

    var kind: Kind
    var title: String
    var size: Int64
    var status = DiskUsage.Status.read
    var canEnter = false
    /// Position in the list, so that the map and the list use the same color.
    var position = 0

    var id: String {
        switch kind {
        case .folder(let index): "folder-\(index)"
        case .files: "files"
        case .smaller: "smaller"
        case .rest: "rest"
        }
    }

    /// Everything in the folder at `index`, largest first. What was not read comes last,
    /// without a size.
    static func all(of index: Int, in usage: DiskUsage, space: DiskSpace?) -> [DiskBlock] {
        let folder = usage.folders[index]
        var blocks = folder.children.map { child in
            let item = usage.folders[child]
            return DiskBlock(
                kind: .folder(child), title: index == 0 ? homeTitle(item.name) : DisplayText.printable(item.name),
                size: item.size, status: item.status, canEnter: DiskModel.canEnter(item))
        }
        if folder.files > 0 { blocks.append(DiskBlock(kind: .files, title: "Arquivos soltos", size: folder.files)) }
        if folder.smaller > 0 {
            blocks.append(DiskBlock(kind: .smaller, title: "Pastas pequenas", size: folder.smaller))
        }
        if index == 0, let rest = space.map(usage.rest(of:)), rest > 0 {
            blocks.append(DiskBlock(kind: .rest, title: "macOS e não medido", size: rest))
        }
        let read = blocks.filter { $0.status == .read && $0.size > 0 }
        let sorted = read.enumerated().sorted {
            $0.element.size != $1.element.size ? $0.element.size > $1.element.size : $0.offset < $1.offset
        }.map(\.element)
        return (sorted + blocks.filter { $0.status != .read }).enumerated().map { position, block in
            var block = block
            block.position = position
            return block
        }
    }

    /// Beyond these the rectangles are too small to read or to click: the list has them all.
    static let limit = 16

    /// The ones to draw, largest first, with the last ones joined.
    static func drawn(_ blocks: [DiskBlock]) -> [DiskBlock] {
        let read = blocks.filter { $0.status == .read }
        guard read.count > limit else { return read }
        let small = read.filter { $0.kind == .smaller }
        let told = read.filter { $0.kind != .smaller }
        let others = small + told.dropFirst(limit - 1)
        let joined = DiskBlock(kind: .smaller, title: "Outros", size: others.reduce(0) { $0 + $1.size })
        return (told.prefix(limit - 1) + [joined]).sorted { $0.size > $1.size }
    }

    /// As the Finder calls them.
    static func homeTitle(_ name: String) -> String {
        switch name {
        case "Applications": "Aplicativos"
        case "Desktop": "Mesa"
        case "Documents": "Documentos"
        case "Library": "Biblioteca"
        case "Movies": "Filmes"
        case "Music": "Música"
        case "Pictures": "Imagens"
        case "Public": "Público"
        case ".Trash": "Lixeira"
        default: DisplayText.printable(name)
        }
    }
}

/// Splits a rectangle in proportion to the sizes, keeping each part close to a square.
enum Treemap {
    /// One rectangle for each of `sizes`, which must be positive and largest first.
    static func layout(_ sizes: [Double], in bounds: CGRect) -> [CGRect] {
        let total = sizes.reduce(0, +)
        guard total > 0, bounds.width > 0, bounds.height > 0 else { return sizes.map { _ in .zero } }
        let scale = bounds.width * bounds.height / total
        var rects: [CGRect] = []
        var free = bounds
        var row: [Double] = []

        func worst(_ row: [Double], side: Double) -> Double {
            let sum = row.reduce(0, +)
            guard let largest = row.first, let smallest = row.last, smallest > 0 else { return .infinity }
            return max(side * side * largest / (sum * sum), sum * sum / (side * side * smallest))
        }
        /// Puts the row along the shorter side of what is free.
        func place(_ row: [Double]) {
            let sum = row.reduce(0, +)
            var offset = 0.0
            if free.width >= free.height {
                let width = min(sum / free.height, free.width)
                for area in row {
                    let height = free.height * area / sum
                    rects.append(CGRect(x: free.minX, y: free.minY + offset, width: width, height: height))
                    offset += height
                }
                free = CGRect(x: free.minX + width, y: free.minY, width: free.width - width, height: free.height)
            } else {
                let height = min(sum / free.width, free.height)
                for area in row {
                    let width = free.width * area / sum
                    rects.append(CGRect(x: free.minX + offset, y: free.minY, width: width, height: height))
                    offset += width
                }
                free = CGRect(x: free.minX, y: free.minY + height, width: free.width, height: free.height - height)
            }
        }

        for size in sizes {
            let area = size * scale
            let side = min(free.width, free.height)
            if row.isEmpty || worst(row + [area], side: side) <= worst(row, side: side) {
                row.append(area)
            } else {
                place(row)
                row = [area]
            }
        }
        if !row.isEmpty { place(row) }
        return rects
    }
}
