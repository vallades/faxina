import FaxinaCore
import Foundation
import Observation

/// Large personal files.
@MainActor @Observable
public final class LargeFilesModel: FileMoveModel {
    enum MinimumSize: Int64, CaseIterable {
        case fifty = 50_000_000
        case hundred = 100_000_000
        case fiveHundred = 500_000_000
        case thousand = 1_000_000_000

        static let scanned = MinimumSize.fifty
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
    var minimumSize = MinimumSize.hundred
    var age = Age.any

    private let scannedSize: Int64

    init(environment: AppEnvironment, scannedSize: Int64 = MinimumSize.scanned.rawValue) {
        self.scannedSize = scannedSize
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

    override var hasResults: Bool { result != nil }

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
