import Darwin
import FaxinaCore

/// The copies Faxina compared, shared by every screen that moves files, so that any of
/// them can say when none would be left. Forgotten when the app closes.
@MainActor
final class KnownCopies {
    private var groups: [[String: FoundFile]] = []

    /// What a search for duplicates found. Each group has one content.
    func found(_ new: [DuplicateGroup]) {
        for group in new {
            var files = Dictionary(group.files.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
            for index in groups.indices {
                let same = groups[index].contains { files[$0.key] == $0.value }
                if same {
                    files.merge(groups[index]) { newer, _ in newer }
                    groups[index] = [:]
                } else {
                    // A path that now has other content.
                    for path in files.keys { groups[index][path] = nil }
                }
            }
            groups.removeAll(where: \.isEmpty)
            groups.append(files)
        }
    }

    /// Of the files of `review`, the ones that would leave no copy of their content.
    /// One with a keeper never does: the keeper is compared with it before it goes.
    func last(in review: FileReview) -> [String] {
        let leaving = Set(review.items.map(\.path).filter { review.keepers[$0] == nil })
        return groups.filter { $0.keys.contains(where: leaving.contains) }.flatMap { group in
            // One removed or changed since does not count as a copy that stays.
            let there = group.values.filter(\.isStillThere).map(\.path)
            return leaving.isSuperset(of: there) ? there.sorted() : []
        }
    }
}
