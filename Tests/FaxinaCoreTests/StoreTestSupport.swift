import Foundation

/// A fresh folder under the system temporary directory, removed after `body`.
func withTemporaryDirectory(_ body: (URL) throws -> Void) throws {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("faxina-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: url) }
    try body(url)
}

func write(_ text: String, to url: URL) throws {
    try Data(text.utf8).write(to: url)
}
