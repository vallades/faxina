import Foundation

/// Where the tests create their throwaway folders. `FAXINA_TEST_DIR` keeps
/// everything they create and delete inside one folder of your choosing.
enum TestDirectory {
    static var base: URL {
        if let path = ProcessInfo.processInfo.environment["FAXINA_TEST_DIR"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.temporaryDirectory
    }
}
