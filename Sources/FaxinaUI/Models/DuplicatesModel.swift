import FaxinaCore
import Foundation
import Observation

/// Files with the same content. The person says which copy of each group stays.
@MainActor @Observable
public final class DuplicatesModel: FileMoveModel {
    enum Fate: Equatable {
        case stays
        /// Shares its space with the one that stays, so removing it frees nothing.
        case staysToo
        case goes
    }

    public private(set) var result: DuplicateScanResult?
    /// The file whose copies were looked for, instead of every duplicate.
    public private(set) var checkedFile: String?
    /// Groups whose other copies should go.
    public private(set) var selection: Set<String> = []
    /// By group, the path of the copy that stays, when it is not the suggested one.
    private var kept: [String: String] = [:]

    private let scannedSize: Int64

    init(environment: AppEnvironment, scannedSize: Int64 = DuplicateFinder.minimumSize) {
        self.scannedSize = scannedSize
        super.init(in: environment)
    }

    // MARK: - Look

    public func scan() async {
        let minimum = scannedSize
        await look { config, home, report in
            try await DuplicateFinder(config: config, minimumSize: minimum, home: home).scan(progress: report)
        } store: {
            result = $0
        }
    }

    /// Looks for copies of one file.
    public func scan(for file: URL) async {
        await look { config, home, report in
            try await DuplicateFinder(config: config, home: home).copies(of: file, progress: report)
        } store: {
            result = $0
            checkedFile = file.path
        }
    }

    override var hasResults: Bool { result != nil }

    override func forgetResults() {
        result = nil
        checkedFile = nil
        selection = []
        kept = [:]
    }

    /// A group with a single file left is no longer a duplicate.
    override func remove(_ gone: Set<String>) {
        selection = []
        guard var groups = result?.groups else { return }
        for index in groups.indices { groups[index].files.removeAll { gone.contains($0.path) } }
        groups.removeAll { $0.files.count < 2 }
        result?.groups = groups
    }

    // MARK: - Choice

    func keeper(of group: DuplicateGroup) -> FoundFile {
        group.files.first { $0.path == kept[group.id] } ?? group.files[0]
    }

    func keep(_ file: FoundFile, in group: DuplicateGroup) {
        guard case .results = phase, group.files.contains(file) else { return }
        kept[group.id] = file.path
    }

    func fate(of file: FoundFile, in group: DuplicateGroup) -> Fate {
        let keeper = keeper(of: group)
        if file == keeper { return .stays }
        return file.sharesStorage(with: keeper) ? .staysToo : .goes
    }

    func freed(_ group: DuplicateGroup) -> Int64 { group.freed(keeping: keeper(of: group)) }

    func set(_ group: DuplicateGroup, selected: Bool) {
        guard case .results = phase, !group.isAlreadyShared else { return }
        if selected { selection.insert(group.id) } else { selection.remove(group.id) }
    }

    public func clearSelection() {
        guard case .results = phase else { return }
        selection = []
    }

    var selectedGroups: [DuplicateGroup] {
        (result?.groups ?? []).filter { selection.contains($0.id) }
    }

    public func review() async {
        let choices = selectedGroups.map { $0.choice(keeping: keeper(of: $0)) }
        guard !choices.isEmpty else { return }
        await check { try $0.review(choices) }
    }
}
