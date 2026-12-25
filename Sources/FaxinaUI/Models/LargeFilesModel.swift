import FaxinaCore
import Foundation
import Observation

/// Personal files in a list with filters: the large ones in the chosen folders, or
/// the ones in Downloads.
@MainActor @Observable
public final class LargeFilesModel: FileMoveModel {
    enum Place {
        case chosenFolders, downloads
    }

    enum MinimumSize: Int64, CaseIterable {
        case one = 1_000_000
        case ten = 10_000_000
        case fifty = 50_000_000
        case hundred = 100_000_000
        case fiveHundred = 500_000_000
        case thousand = 1_000_000_000
    }

    enum Age: Int, CaseIterable {
        case any = 0
        case month = 1
        case halfYear = 6
        case year = 12
    }

    public private(set) var result: FileScanResult?
    /// Paths of the chosen files.
    public private(set) var selection: Set<String> = []

    /// `nil` shows every kind.
    var kind: FileKind?
    var minimumSize: MinimumSize
    var age = Age.any

    let place: Place
    /// Smallest first. Nothing below the first is looked for.
    let sizes: [MinimumSize]
    private let scannedSize: Int64

    init(environment: AppEnvironment, place: Place = .chosenFolders, scannedSize: Int64? = nil) {
        self.place = place
        switch place {
        case .chosenFolders:
            sizes = [.fifty, .hundred, .fiveHundred, .thousand]
            minimumSize = .hundred
        case .downloads:
            sizes = [.one, .ten, .hundred, .thousand]
            minimumSize = .one
        }
        self.scannedSize = scannedSize ?? sizes[0].rawValue
        super.init(in: environment)
    }

    public func scan() async {
        let minimum = scannedSize
        await look { config, home, report in
            try await FileScanner(config: config, minimumSize: minimum, home: home).scan(progress: report)
        } store: {
            result = $0
        }
    }

    public func review() async {
        let files = selectedFiles
        guard !files.isEmpty else { return }
        await check { try $0.review(files) }
    }

    /// Downloads is looked at only from its own screen, when asked.
    override func scope(_ config: Config) throws -> Config {
        switch place {
        case .chosenFolders: config
        case .downloads: try config.lookingForFiles(in: downloads, home: environment.home)
        }
    }

    private var downloads: URL { environment.home.appendingPathComponent("Downloads") }

    /// Where Downloads really is, when it is a link.
    var downloadsPath: String { downloads.resolvingSymlinksInPath().path }

    override var hasResults: Bool { result != nil }
    override var hasChoice: Bool { !selection.isEmpty }

    override func forgetResults() {
        result = nil
        selection = []
    }

    override func lists(anyOf paths: Set<String>) -> Bool {
        result?.files.contains { paths.contains($0.path) } == true
    }

    override func remove(_ gone: Set<String>) {
        result?.files.removeAll { gone.contains($0.path) }
        selection.subtract(gone)
    }

    override func clearChoice() { selection = [] }

    // MARK: - Choice

    func visibleFiles(now: Date = Date()) -> [FoundFile] {
        filtered(result?.files ?? [], now: now)
    }

    func filtered(_ files: [FoundFile], now: Date) -> [FoundFile] {
        let limit = Calendar.current.date(byAdding: .month, value: -age.rawValue, to: now) ?? now
        return files.filter { file in
            (kind == nil || file.kind == kind)
                && file.size >= minimumSize.rawValue
                && (age == .any || file.lastActivity < limit)
        }
    }

    public func set(_ file: FoundFile, selected: Bool) {
        guard case .results = phase else { return }
        if selected { selection.insert(file.path) } else { selection.remove(file.path) }
    }

    public func clearSelection() {
        guard case .results = phase else { return }
        selection = []
    }

    /// Everything chosen, also what the filters hide now.
    public var selectedFiles: [FoundFile] {
        (result?.files ?? []).filter { selection.contains($0.path) }
    }
}
