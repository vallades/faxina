import Foundation
import Testing

@testable import FaxinaCore

@Suite struct PackagedResourceTests {
    @Test func theCommandLineInsideTheAppFindsItsRules() throws {
        try withTemporaryDirectory { directory in
            let contents = directory.appendingPathComponent("Faxina.app/Contents")
            for folder in ["Helpers", "Resources"] {
                try FileManager.default.createDirectory(
                    at: contents.appendingPathComponent(folder), withIntermediateDirectories: true)
            }
            try write("x", to: contents.appendingPathComponent("Helpers/faxina"))
            let link = directory.appendingPathComponent("faxina")
            try FileManager.default.createSymbolicLink(
                at: link, withDestinationURL: contents.appendingPathComponent("Helpers/faxina"))
            for program in [contents.appendingPathComponent("Helpers/faxina"), link] {
                let folders = ConfigStore.resourceFolders(program: program, resources: nil)
                #expect(folders.map { $0.resolvingSymlinksInPath().path } == [
                    contents.appendingPathComponent("Resources").resolvingSymlinksInPath().path
                ])
            }
            let other = directory.appendingPathComponent("bin/faxina")
            #expect(ConfigStore.resourceFolders(program: other, resources: directory) == [directory])
        }
    }
}
