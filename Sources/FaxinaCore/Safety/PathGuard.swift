import Foundation

public enum GuardError: Error, Equatable, Sendable {
    case notFound(String)
    case outsideAllowedRoots(String)
    case protectedPath(String)
    case symbolicLink(String)
    case otherVolume(String)
}

public struct PathGuard: Sendable {
    public let allowedRoots: [URL]
    public let protectedPaths: [URL]

    public init(allowedRoots: [URL], protectedPaths: [URL]) {
        self.allowedRoots = allowedRoots
        self.protectedPaths = protectedPaths
    }

    /// Throws `GuardError` unless `url` is safe to act on.
    ///
    /// Containment is decided by filesystem identity (device + inode), not by
    /// comparing strings, so letter case, Unicode normalization and aliases such
    /// as `/var` -> `/private/var` cannot be used to slip past a rule. Symbolic
    /// links *above* an allowed root are tolerated, links below it are not.
    ///
    /// The answer describes the disk at the time of the call: whoever acts on the
    /// path must call this (and compare `identity(of:)`) right before acting.
    /// Mount points *inside* the target are not inspected.
    public func check(_ url: URL) throws {
        // `..` is refused outright: the kernel resolves it after following
        // links, so no lexical reading of it can be trusted.
        guard let components = SafetyFS.components(of: url), !components.contains("..") else {
            throw GuardError.outsideAllowedRoots(url.path)
        }
        let path = SafetyFS.join(components)

        let target: SafetyFS.Info
        switch SafetyFS.lstat(path) {
        case .success(let info): target = info
        case .failure(let error): throw GuardError.notFound(error.describe(path))
        }
        if target.isSymbolicLink { throw GuardError.symbolicLink(path) }

        try checkRoots(components: components, target: target)
        try checkProtected(components: components, target: target)
    }

    /// `lstat` based: never follows a final symbolic link.
    public static func identity(of url: URL) throws -> FileIdentity {
        guard let components = SafetyFS.components(of: url) else {
            throw GuardError.notFound(url.path)
        }
        // `..` is passed through untouched so that the kernel resolves it.
        let path = SafetyFS.join(components)
        switch SafetyFS.lstat(path) {
        case .success(let info):
            return FileIdentity(device: info.id.device, inode: info.id.inode, changeTime: info.changeTime)
        case .failure(let error):
            throw GuardError.notFound(error.describe(path))
        }
    }

    // MARK: - Allowed roots

    private func checkRoots(components: [String], target: SafetyFS.Info) throws {
        let path = SafetyFS.join(components)
        // prefixes[i] is the path made of the first i components.
        let prefixes = (0...components.count).map { SafetyFS.join(components.prefix($0)) }
        let followed = prefixes.map { try? SafetyFS.stat($0).get().id }

        var roots: [(components: [String], info: SafetyFS.Info)] = []
        for root in allowedRoots {
            guard let rootComponents = SafetyFS.components(of: root),
                  case .success(let info) = SafetyFS.stat(SafetyFS.join(rootComponents)),
                  info.isDirectory
            else { continue }
            roots.append((rootComponents, info))
        }

        // Neither a root itself nor a folder that holds one.
        for root in roots where SafetyFS.chain(root.components).contains(target.id) {
            throw GuardError.outsideAllowedRoots(path)
        }

        var rejection: GuardError?
        for root in roots {
            // The shallowest match, so that a link below the root that points
            // back at it cannot pose as the root and skip the link check.
            guard let start = followed.dropLast().firstIndex(of: root.info.id) else { continue }
            var failure: GuardError?
            for prefix in prefixes[(start + 1)...] {
                guard case .success(let info) = SafetyFS.lstat(prefix) else {
                    failure = .notFound(prefix)
                    break
                }
                if info.isSymbolicLink {
                    failure = .symbolicLink(prefix)
                    break
                }
                if info.id.device != root.info.id.device {
                    failure = .otherVolume(prefix)
                    break
                }
            }
            guard let failure else { return }
            rejection = rejection ?? failure
        }
        throw rejection ?? GuardError.outsideAllowedRoots(path)
    }

    // MARK: - Protected paths

    private func checkProtected(components: [String], target: SafetyFS.Info) throws {
        let path = SafetyFS.join(components)
        guard let physical = SafetyFS.realPath(path) else {
            throw GuardError.notFound(path)
        }
        let physicalComponents = SafetyFS.split(physical)

        // The target and everything above it, both as written and as resolved.
        var ancestors = Set<SafetyFS.ID>()
        for list in [components, physicalComponents] {
            for count in 0...list.count {
                if case .success(let info) = SafetyFS.stat(SafetyFS.join(list.prefix(count))) {
                    ancestors.insert(info.id)
                }
            }
        }
        let targetForms = [components, physicalComponents].map(SafetyFS.folded)

        for protected in protectedPaths {
            guard let written = SafetyFS.components(of: protected) else {
                throw GuardError.protectedPath(protected.path)
            }
            let protectedString = SafetyFS.join(written)

            switch SafetyFS.stat(protectedString) {
            case .success(let info):
                // The target is the protected item or lives below it.
                if ancestors.contains(info.id) { throw GuardError.protectedPath(path) }
            case .failure(let error) where error.isMissing:
                break
            case .failure(let error):
                // Cannot tell what it points to, so nothing can be cleared.
                throw GuardError.protectedPath(error.describe(protectedString))
            }

            // The target holds the protected item (or a link on the way to it).
            if SafetyFS.chain(written).contains(target.id) {
                throw GuardError.protectedPath(path)
            }

            // Textual comparison covers protected paths that do not exist.
            // Case is ignored: over-protecting on a case-sensitive volume is fine.
            let protectedForms = [written, SafetyFS.canonical(written)]
                .map { SafetyFS.folded(SafetyFS.collapsingDotDot($0)) }
            for targetForm in targetForms {
                for protectedForm in protectedForms
                where targetForm.starts(with: protectedForm) || protectedForm.starts(with: targetForm) {
                    throw GuardError.protectedPath(path)
                }
            }
        }
    }
}
