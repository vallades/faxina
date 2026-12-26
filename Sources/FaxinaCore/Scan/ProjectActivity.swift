import Foundation

/// When a project was last worked on: the newest modification time of its own files.
struct ProjectActivity: Sendable {
    /// Newest modification time seen. `nil` when there was no file to look at.
    /// For an active project the walk stops early, so it is only a lower bound.
    var newest: Date?
    /// Folders or entries that could not be read.
    var errors: Int

    /// The activity of a project spread over several folders: the newest of all.
    /// `errors` adds what could not even be walked.
    static func combine(_ parts: [ProjectActivity], errors: Int) -> ProjectActivity {
        ProjectActivity(
            newest: parts.compactMap(\.newest).max(),
            errors: parts.reduce(errors) { $0 + $1.errors })
    }

    /// Folders that tools write on their own. A folder named by a rule of the
    /// user's is still looked into, so a mistaken rule cannot hide their work.
    private static let generatedNames: Set<String> = [
        "node_modules", ".next", ".turbo", "target", ".venv", "venv", ".gradle",
    ]

    /// - Parameters:
    ///   - rules: folders a rule matches are generated and say nothing about the
    ///     user's work. A folder that only shares a rule's name is looked into.
    ///   - activeSince: stop as soon as a file at least this new shows up.
    ///   - isCancelled: stops with what it has seen, which is not to be used.
    static func measure(
        directory: String, rules: RuleIndex, activeSince: Date, isCancelled: () -> Bool = { false }
    ) -> ProjectActivity {
        var activity = ProjectActivity(newest: nil, errors: 0)
        var pending = [directory]

        while !isCancelled(), let current = pending.popLast() {
            // Adding, removing and renaming leave no newer file behind, only a
            // newer folder: an unpacked archive keeps the old file dates.
            if let modified = FileSystem.modificationDate(current), modified > (activity.newest ?? .distantPast) {
                activity.newest = modified
                if modified >= activeSince { return activity }
            }

            let listing: FileSystem.Listing
            switch FileSystem.list(current, withModificationDates: true) {
            case .success(let value):
                listing = value
            case .failure(.vanished):
                continue
            case .failure(.unreadable):
                activity.errors += 1
                continue
            }
            activity.errors += listing.errors

            for entry in listing.entries where entry.name != ".git" && entry.name != ".DS_Store" {
                if entry.kind == .directory {
                    if generatedNames.contains(entry.name),
                        rules.rule(named: entry.name, in: current, listing: listing) != nil
                    {
                        continue
                    }
                    pending.append(FileSystem.join(current, entry.name))
                } else if let modified = entry.modified, modified > (activity.newest ?? .distantPast) {
                    activity.newest = modified
                    if modified >= activeSince { return activity }
                }
            }
        }
        return activity
    }
}
