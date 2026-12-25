import FaxinaCore

/// The copies Faxina compared, shared by every screen that moves files, so that any of
/// them can say when none would be left. Forgotten when the app closes.
@MainActor
final class KnownCopies {
    /// By path. All the files of a group have the same content.
    private var groups: [Int: [String: FoundFile]] = [:]
    /// The group of each path: a search may find thousands of them.
    private var groupOf: [String: Int] = [:]
    private var next = 0

    /// What a search for duplicates found.
    func found(_ new: [DuplicateGroup]) {
        for group in new {
            var files = Dictionary(group.files.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
            for id in Set(files.keys.compactMap { groupOf[$0] }) {
                guard var known = groups.removeValue(forKey: id) else { continue }
                if known.contains(where: { files[$0.key]?.isUnchanged(from: $0.value) == true }) {
                    files.merge(known) { newer, _ in newer }
                } else {
                    // Paths that now have other content.
                    for path in files.keys { known[path] = nil }
                    if !known.isEmpty { groups[id] = known }
                }
            }
            for path in files.keys { groupOf[path] = next }
            groups[next] = files
            next += 1
        }
    }

    static let changedMessage =
        "Uma cópia que estava em outro lugar saiu desde a conferência, e agora não sobraria nenhuma. Nada foi movido: confira de novo."

    /// Of the files of `review`, the ones that would leave no copy of their content.
    /// One with a keeper never does: the keeper is compared with it before it goes.
    func last(in review: FileReview) -> [String] {
        let leaving = Set(review.items.map(\.path).filter { review.keepers[$0] == nil })
        return Set(leaving.compactMap { groupOf[$0] }).compactMap { groups[$0] }.flatMap { group in
            // One removed or changed since does not count as a copy that stays.
            let there = group.values.filter(\.isStillThere).map(\.path)
            return leaving.isSuperset(of: there) ? there : []
        }.sorted()
    }
}
