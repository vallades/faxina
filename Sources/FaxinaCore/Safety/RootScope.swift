import Foundation

/// One of the folders to search, or a part of one, by how it is written: says nothing of
/// whether it exists, and only narrows what a search from the roots found.
public struct RootScope: Sendable {
    private let folder: [String]

    /// `nil` when `path` is not written as something inside `roots`.
    public init?(_ path: String, roots: [String]) {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
        let asked = SafetyFS.folded(SafetyFS.split(path))
        guard !asked.contains("..") else { return nil }
        for root in roots {
            // The search tells physical paths, and a root may be written in another way.
            let physical = SafetyFS.folded(SafetyFS.canonical(SafetyFS.split(root)))
            for form in [SafetyFS.folded(SafetyFS.split(root)), physical] where asked.starts(with: form) {
                folder = physical + asked.dropFirst(form.count)
                return
            }
        }
        return nil
    }

    public func contains(_ physicalPath: String) -> Bool {
        SafetyFS.folded(SafetyFS.split(physicalPath)).starts(with: folder)
    }

    /// Absolute, with a single way to write it.
    public static func isPlain(_ path: String) -> Bool {
        let components = SafetyFS.split(path)
        return !components.contains("..") && SafetyFS.join(components) == path
    }
}
