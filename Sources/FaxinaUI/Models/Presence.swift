import AppKit
import Security

/// Whether someone is using Faxina, or just was: not the time to change its screens alone.
@MainActor
public final class Presence {
    public static let shared = Presence()
    nonisolated static let rest: TimeInterval = 5 * 60

    private var leftAt: Date?

    /// From the start of the app, to know when it was left.
    public func start() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(didLeave), name: NSApplication.didResignActiveNotification, object: nil)
    }

    @objc private func didLeave() { leftAt = Date() }

    public var isInUse: Bool {
        // Any event: a window left in front of nobody is not in use.
        let idle = CGEventSource.secondsSinceLastEventType(
            .combinedSessionState, eventType: CGEventType(rawValue: ~0) ?? .null)
        return Self.isInUse(isActive: NSApp?.isActive == true, idle: idle, leftAt: leftAt, now: Date())
    }

    nonisolated static func isInUse(isActive: Bool, idle: TimeInterval, leftAt: Date?, now: Date) -> Bool {
        if isActive { return idle < rest }
        guard let leftAt else { return false }
        return (0..<rest).contains(now.timeIntervalSince(leftAt))
    }
}

/// How macOS tells this copy of Faxina from another one. When it changes, macOS forgets
/// the permissions it had: with a local signature, at each build.
public enum AppIdentity {
    public static let current: String = {
        var code: SecCode?
        var file: SecStaticCode?
        var requirement: SecRequirement?
        var text: CFString?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
            SecCodeCopyStaticCode(code, [], &file) == errSecSuccess, let file,
            SecCodeCopyDesignatedRequirement(file, [], &requirement) == errSecSuccess, let requirement,
            SecRequirementCopyString(requirement, [], &text) == errSecSuccess, let text
        else { return "" }
        return text as String
    }()
}
