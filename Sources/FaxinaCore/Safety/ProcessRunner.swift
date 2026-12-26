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
    /// program and the ones it started are asked to end, and killed `grace` seconds later.
    /// One that it leaves running after ending well is not waited for: do not use this with
    /// a program whose answer comes from another that outlives it.
    ///
    /// Its input is empty. With `keepsInputOpen`, it is a pipe where nothing is ever written,
    /// for a program that would keep reading an empty input again and again.
    ///
    /// When `isCancelled` starts to say so, it ends the same way as at the deadline, and
    /// `CancellationError` is thrown.
    static func run(
        executableURL: URL, arguments: [String], environment: [String: String],
        directory: URL? = nil, keepsInputOpen: Bool = false, timeout: TimeInterval, grace: TimeInterval = 0,
        isCancelled: (() -> Bool)? = nil
    ) throws -> Output {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        process.environment = environment
        if let directory { process.currentDirectoryURL = directory }

        let output = Pipe()
        let errors = Pipe()
        let input = keepsInputOpen ? Pipe() : nil
        process.standardInput = input ?? FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = errors
        var isInputOpen = input != nil
        func endInput() {
            guard isInputOpen else { return }
            isInputOpen = false
            try? input?.fileHandleForWriting.close()
        }
        defer {
            try? output.fileHandleForReading.close()
            try? errors.fileHandleForReading.close()
            try? input?.fileHandleForReading.close()
            endInput()
        }
        try process.run()
        try? output.fileHandleForWriting.close()
        try? errors.fileHandleForWriting.close()
        // The programs it starts are in its group, when it has one of its own.
        let pid = process.processIdentifier
        let everyone = getpgid(pid) == pid ? -pid : pid

        func end() {
            if grace > 0 {
                kill(everyone, SIGTERM)
                let limit = Date().addingTimeInterval(grace)
                while process.isRunning, Date() < limit { usleep(50_000) }
            }
            if process.isRunning || everyone < 0 { kill(everyone, SIGKILL) }
            process.waitUntilExit()
        }

        func checkCancellation() throws {
            guard isCancelled?() == true else { return }
            end()
            throw CancellationError()
        }

        // Both pipes are drained together so that neither can fill up and stall
        // the program.
        var descriptors = [output, errors].map {
            pollfd(fd: $0.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
        }
        var collected = [Data(), Data()]
        var chunk = [UInt8](repeating: 0, count: 65_536)
        let deadline = Date().addingTimeInterval(timeout)
        while descriptors.contains(where: { $0.fd >= 0 }) {
            try checkCancellation()
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 {
                end()
                throw Failure.timedOut
            }
            // Looked at before: whatever it wrote is already there to be read.
            let ended = !process.isRunning
            let ready = poll(&descriptors, nfds_t(descriptors.count), Int32(min(remaining * 1000, isCancelled == nil ? 1000 : 200)) + 1)
            if ready < 0 {
                if errno == EINTR { continue }
                let code = errno
                kill(everyone, SIGKILL)
                process.waitUntilExit()
                throw Failure.unreadable(errno: code)
            }
            if ready == 0, ended { break }
            for index in descriptors.indices where descriptors[index].revents != 0 {
                let count = read(descriptors[index].fd, &chunk, chunk.count)
                if count > 0 {
                    collected[index].append(contentsOf: chunk[0..<count])
                } else if count == 0 || errno != EINTR {
                    descriptors[index].fd = -1
                }
            }
        }
        // It may close its outputs and go on.
        endInput()
        while process.isRunning {
            try checkCancellation()
            if deadline.timeIntervalSinceNow <= 0 {
                end()
                throw Failure.timedOut
            }
            usleep(1000)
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
