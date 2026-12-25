import Foundation

/// Where the tests create their throwaway folders. `FAXINA_TEST_DIR` keeps
/// everything they create and delete inside one folder of your choosing.
/// Folders made here have names ending in `.noindex`: Spotlight opens new files to
/// index them, and a file in use is refused, as it should be.
enum TestDirectory {
    static var base: URL {
        if let path = ProcessInfo.processInfo.environment["FAXINA_TEST_DIR"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.temporaryDirectory
    }
}
