import Foundation

public struct InUseError: Error, Equatable, Sendable, LocalizedError {
    /// In Portuguese.
    public var message: String
    public var errorDescription: String? { message }
    public init(_ message: String) { self.message = message }
}

public struct OpenProcess: Equatable, Sendable {
    public var pid: Int32
    public var command: String
    public var path: String

    public init(pid: Int32, command: String, path: String) {
        self.pid = pid
        self.command = command
        self.path = path
    }
}

/// What processes have open at one moment.
public struct InUseSnapshot: Sendable {
    /// Processes with a file open or mapped inside `folder` (or working in it), or
    /// with their working directory anywhere inside `project`.
    public func users(of folder: String, project: String) -> [OpenProcess] {
        fatalError("stub")
    }
}

public struct InUseGuard: Sendable {
    public let executableURL: URL
    public let timeout: TimeInterval

    public init() {
        self.init(executableURL: URL(fileURLWithPath: "/usr/sbin/lsof"))
    }

    public init(executableURL: URL, timeout: TimeInterval = 60) {
        self.executableURL = executableURL
        self.timeout = timeout
    }

    /// Throws `InUseError` when lsof cannot give a believable answer.
    public func snapshot() throws -> InUseSnapshot {
        fatalError("stub")
    }
}
