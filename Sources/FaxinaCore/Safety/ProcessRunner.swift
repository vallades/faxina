import Foundation

/// Runs a program without a shell, collecting both of its outputs under a
/// deadline. Shared by the guards that ask another program a question.
enum ProcessRunner {
    struct Output {
        var pid: Int32
        var status: Int32
        var stdout: Data
        var stderr: Data
    }

    enum Failure: Error {
        /// Still writing at the deadline; it has been killed.
        case timedOut
        /// Its output could not be read; it has been killed.
        case unreadable(errno: Int32)
        case signalled
    }

    /// Errors from launching the program are passed on as they are. At the deadline the
    /// program is asked to end, and killed `grace` seconds later.
    static func run(
        executableURL: URL, arguments: [String], environment: [String: String],
        directory: URL? = nil, timeout: TimeInterval, grace: TimeInterval = 0
    ) throws -> Output {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        process.environment = environment
        if let directory { process.currentDirectoryURL = directory }

        let output = Pipe()
        let errors = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = errors
        defer {
            try? output.fileHandleForReading.close()
            try? errors.fileHandleForReading.close()
        }
        try process.run()
        try? output.fileHandleForWriting.close()
        try? errors.fileHandleForWriting.close()

        // Both pipes are drained together so that neither can fill up and stall
        // the program.
        var descriptors = [output, errors].map {
            pollfd(fd: $0.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
        }
        var collected = [Data(), Data()]
        var chunk = [UInt8](repeating: 0, count: 65_536)
        let deadline = Date().addingTimeInterval(timeout)
        while descriptors.contains(where: { $0.fd >= 0 }) {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 {
                if grace > 0 {
                    process.terminate()
                    let limit = Date().addingTimeInterval(grace)
                    while process.isRunning, Date() < limit { usleep(50_000) }
                }
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                process.waitUntilExit()
                throw Failure.timedOut
            }
            let ready = poll(&descriptors, nfds_t(descriptors.count), Int32(min(remaining * 1000, 1000)) + 1)
            if ready < 0 {
                if errno == EINTR { continue }
                let code = errno
                kill(process.processIdentifier, SIGKILL)
                process.waitUntilExit()
                throw Failure.unreadable(errno: code)
            }
            for index in descriptors.indices where descriptors[index].revents != 0 {
                let count = read(descriptors[index].fd, &chunk, chunk.count)
                if count > 0 {
                    collected[index].append(contentsOf: chunk[0..<count])
                } else if count == 0 || errno != EINTR {
                    descriptors[index].fd = -1
                }
            }
        }
        process.waitUntilExit()
        guard process.terminationReason == .exit else {
            throw Failure.signalled
        }
        return Output(
            pid: process.processIdentifier, status: process.terminationStatus,
            stdout: collected[0], stderr: collected[1])
    }
}
