import Foundation

func configURL(_ path: String?) -> URL? {
    path.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
}

func printError(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

/// File names may hold newlines or escape sequences: never send them raw to the terminal.
func printable(_ text: String) -> String {
    var result = String.UnicodeScalarView()
    for scalar in text.unicodeScalars {
        result.append(scalar.properties.generalCategory == .control ? "?" : scalar)
    }
    return String(result)
}

/// Progress on stderr: one rewritten line on a terminal, plain lines otherwise.
final class ProgressLine: @unchecked Sendable {
    private let lock = NSLock()
    private let interactive = isatty(STDERR_FILENO) != 0
    private var dirty = false

    func show(_ message: String) {
        lock.lock()
        defer { lock.unlock() }
        var text = printable(message)
        guard interactive else { return printError(text) }
        var size = winsize()
        let columns = ioctl(STDERR_FILENO, TIOCGWINSZ, &size) == 0 && size.ws_col > 0 ? Int(size.ws_col) : 80
        // Keep the end: with paths it is the informative part.
        if text.count >= columns { text = "..." + text.suffix(max(columns - 4, 0)) }
        FileHandle.standardError.write(Data("\r\u{1B}[2K\(text)".utf8))
        dirty = true
    }

    func finish() {
        lock.lock()
        defer { lock.unlock() }
        if dirty { FileHandle.standardError.write(Data("\r\u{1B}[2K".utf8)) }
        dirty = false
    }
}
