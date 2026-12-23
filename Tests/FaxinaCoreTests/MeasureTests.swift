import Darwin
import Foundation
import Testing

@testable import FaxinaCore

private struct Sandbox {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("measure-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func remove() {
        // Restore permissions first so that unreadable folders can be deleted.
        if let paths = FileManager.default.enumerator(atPath: root.path) {
            for case let path as String in paths { chmod(root.appendingPathComponent(path).path, 0o755) }
        }
        try? FileManager.default.removeItem(at: root)
    }

    func url(_ path: String) -> URL { root.appendingPathComponent(path) }

    @discardableResult
    func directory(_ path: String) throws -> URL {
        try FileManager.default.createDirectory(at: url(path), withIntermediateDirectories: true)
        return url(path)
    }

    /// Random bytes, flushed so that blocks are allocated.
    func write(_ path: String, bytes: Int, at offset: Int = 0, truncate: Bool = true) throws {
        let flags = O_WRONLY | O_CREAT | (truncate ? O_TRUNC : 0)
        let descriptor = open(url(path).path, flags, 0o644)
        try #require(descriptor >= 0)
        defer { close(descriptor) }
        var data = [UInt8](repeating: 0, count: bytes)
        arc4random_buf(&data, bytes)
        try #require(pwrite(descriptor, data, bytes, off_t(offset)) == bytes)
        try #require(fsync(descriptor) == 0)
    }

    func clone(_ source: String, _ destination: String) throws {
        try #require(clonefile(url(source).path, url(destination).path, 0) == 0)
    }

    func allocated(_ path: String) throws -> Int64 {
        var info = stat()
        try #require(lstat(url(path).path, &info) == 0)
        return Int64(info.st_blocks) * 512
    }
}

private let mib: Int64 = 1 << 20

@Suite struct MeasureTests {
    @Test func plainTreeMatchesStat() throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.directory("a/b/c")
        try box.write("a/one", bytes: 10)
        try box.write("a/b/two", bytes: 100_000)
        try box.write("a/b/c/empty", bytes: 0)

        let size = try RealSizeMeter().measure(box.url("a"))

        let expected = try ["a", "a/one", "a/b", "a/b/two", "a/b/c", "a/b/c/empty"]
            .reduce(Int64(0)) { try $0 + box.allocated($1) }
        #expect(size == SizeMeasurement(apparent: expected, real: expected, fileCount: 3, errors: 0))
    }

    @Test func manyEntriesSpanSeveralBulkCalls() throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.directory("many")
        for index in 0..<3000 { try Data("x".utf8).write(to: box.url("many/file-with-a-long-name-\(index)")) }

        let size = try RealSizeMeter().measure(box.url("many"))

        #expect(size.fileCount == 3000)
        #expect(size.apparent == 3000 * 4096)
        #expect(size.real == size.apparent)
    }

    @Test func hardLinksCountOnceAcrossCalls() throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.directory("first")
        try box.directory("second")
        try box.write("first/file", bytes: Int(mib))
        try #require(link(box.url("first/file").path, box.url("first/same").path) == 0)
        try #require(link(box.url("first/file").path, box.url("second/other").path) == 0)

        let meter = RealSizeMeter()
        let first = try meter.measure(box.url("first"))
        let second = try meter.measure(box.url("second"))

        #expect(first.apparent == 2 * mib)
        #expect(first.real == mib)
        #expect(second.apparent == mib)
        #expect(second.real == 0)
    }

    @Test(arguments: [100, 100_000, 1 << 20])
    func clonesCountOnceAcrossCalls(bytes: Int) throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.directory("store")
        try box.directory("project")
        try box.write("store/file", bytes: bytes)
        try box.clone("store/file", "project/a")
        try box.clone("store/file", "project/b")
        let one = try box.allocated("store/file")

        let meter = RealSizeMeter()
        let project = try meter.measure(box.url("project"))
        let store = try meter.measure(box.url("store"))

        #expect(project.apparent == 2 * one)
        #expect(project.real == one)
        #expect(store.apparent == one)
        #expect(store.real == 0)
    }

    @Test func partiallyModifiedCloneAddsOnlyItsOwnBlocks() throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.directory("t")
        try box.write("t/original", bytes: Int(mib))
        try box.clone("t/original", "t/changed")
        try box.write("t/changed", bytes: 4096, at: 65536, truncate: false)

        let size = try RealSizeMeter().measure(box.url("t"))

        #expect(size.apparent == 2 * mib)
        // APFS copies on write in units that may exceed the 4 KiB written.
        #expect(size.real > mib)
        #expect(size.real <= mib + 128 * 1024)
    }

    @Test(arguments: [["pure", "changed"], ["changed", "pure"]])
    func modifiedCloneBesideFullClonesInEitherOrder(order: [String]) throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.directory("pure")
        try box.directory("changed")
        try box.write("pure/original", bytes: Int(mib))
        try box.clone("pure/original", "pure/copy")
        try box.clone("pure/original", "changed/copy")
        try box.write("changed/copy", bytes: 4096, at: 65536, truncate: false)

        let meter = RealSizeMeter()
        let real = try order.reduce(Int64(0)) { try $0 + meter.measure(box.url($1)).real }

        #expect(real > mib)
        #expect(real <= mib + 128 * 1024)
    }

    @Test func cloneThatOutlivedItsOriginalCountsInFull() throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.directory("t")
        try box.write("original", bytes: Int(mib))
        try box.clone("original", "t/survivor")
        try FileManager.default.removeItem(at: box.url("original"))

        #expect(try RealSizeMeter().measure(box.url("t")).real == mib)
    }

    @Test func measuringAgainAddsNothing() throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.directory("a/b")
        try box.write("a/b/file", bytes: 50_000)

        let meter = RealSizeMeter()
        let child = try meter.measure(box.url("a/b"))
        let parent = try meter.measure(box.url("a"))
        let again = try meter.measure(box.url("a"))

        #expect(child.real == child.apparent)
        #expect(parent.real == 0)
        #expect(again == SizeMeasurement(apparent: child.apparent, real: 0, fileCount: 1, errors: 0))
    }

    @Test func symlinksAreNeverFollowed() throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.directory("outside")
        try box.directory("inside")
        try box.write("outside/big", bytes: Int(mib))
        try #require(symlink(box.url("outside").path, box.url("inside/to-folder").path) == 0)
        try #require(symlink(box.url("outside/big").path, box.url("inside/to-file").path) == 0)
        try #require(symlink("missing", box.url("inside/broken").path) == 0)
        try #require(symlink(box.url("outside").path, box.url("root-link").path) == 0)

        let inside = try RealSizeMeter().measure(box.url("inside"))
        let link = try RealSizeMeter().measure(box.url("root-link"))

        #expect(inside == SizeMeasurement(apparent: 0, real: 0, fileCount: 3, errors: 0))
        #expect(link == SizeMeasurement(apparent: 0, real: 0, fileCount: 1, errors: 0))
    }

    @Test func singleFileRootAndMissingRoot() throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.write("file", bytes: 5000)

        let meter = RealSizeMeter()
        let size = try meter.measure(box.url("file"))

        #expect(size == SizeMeasurement(apparent: 8192, real: 8192, fileCount: 1, errors: 0))
        #expect(throws: POSIXError.self) { try meter.measure(box.url("nothing")) }
    }

    @Test func unreadableFolderIsReportedAndTheRestIsMeasured() throws {
        try #require(getuid() != 0)
        let box = try Sandbox()
        defer { box.remove() }
        try box.directory("t/locked")
        try box.write("t/locked/hidden", bytes: 5000)
        try box.write("t/visible", bytes: 5000)
        try #require(chmod(box.url("t/locked").path, 0) == 0)

        let size = try RealSizeMeter().measure(box.url("t"))

        #expect(size.errors == 1)
        #expect(size.fileCount == 1)
        #expect(size.real == 8192)
    }

    @Test func pathsLongerThanPathMax() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let name = String(repeating: "d", count: 200)
        var descriptor = open(box.root.path, O_RDONLY | O_DIRECTORY)
        for _ in 0..<8 {
            try #require(mkdirat(descriptor, name, 0o755) == 0)
            let next = openat(descriptor, name, O_RDONLY | O_DIRECTORY)
            close(descriptor)
            descriptor = next
        }
        let file = openat(descriptor, "deep", O_CREAT | O_WRONLY, 0o644)
        try #require(write(file, "x", 1) == 1)
        close(file)
        close(descriptor)

        let size = try RealSizeMeter().measure(box.root)

        #expect(size.errors == 0)
        #expect(size.fileCount == 1)
        #expect(size.apparent == 4096)
    }

    @Test func concurrentCallsCountSharedBlocksOnce() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.directory("store")
        for index in 0..<200 { try box.write("store/\(index)", bytes: 1000) }
        for copy in 0..<8 {
            try box.directory("copy\(copy)")
            for index in 0..<200 { try box.clone("store/\(index)", "copy\(copy)/\(index)") }
        }

        let meter = RealSizeMeter()
        let real = try await withThrowingTaskGroup(of: Int64.self) { group in
            for copy in 0..<8 {
                group.addTask { try meter.measure(box.url("copy\(copy)")).real }
            }
            return try await group.reduce(0, +)
        }

        #expect(real == 200 * 4096)
    }

    @Test func measuringModifiesNothing() throws {
        let box = try Sandbox()
        defer { box.remove() }
        try box.directory("t")
        try box.write("t/original", bytes: Int(mib))
        try box.clone("t/original", "t/changed")
        try box.write("t/changed", bytes: 4096, at: 0, truncate: false)

        func snapshot() throws -> [String] {
            try ["t", "t/original", "t/changed"].map { path in
                var info = stat()
                try #require(lstat(box.url(path).path, &info) == 0)
                return "\(info.st_ino) \(info.st_size) \(info.st_blocks) "
                    + "\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec) "
                    + "\(info.st_ctimespec.tv_sec).\(info.st_ctimespec.tv_nsec)"
            }
        }
        let before = try snapshot()
        _ = try RealSizeMeter().measure(box.url("t"))

        #expect(try snapshot() == before)
    }
}

@Suite struct MeasureVolumeTests {
    /// Removing a folder would reach into a volume mounted inside it.
    @Test func volumeMountedInsideIsReportedAndNotCounted() throws {
        try withTemporaryDirectory { directory in
            func hdiutil(_ arguments: String...) throws -> Bool {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
                process.arguments = arguments
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                try process.run()
                process.waitUntilExit()
                return process.terminationStatus == 0
            }
            let tree = directory.appendingPathComponent("tree")
            let mount = tree.appendingPathComponent("mnt")
            try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
            let image = directory.appendingPathComponent("volume.dmg").path
            // Environments without permission to attach images cannot run this.
            guard try hdiutil("create", "-size", "4m", "-fs", "HFS+", "-volname", "faxina-test", image),
                  try hdiutil("attach", image, "-mountpoint", mount.path, "-nobrowse")
            else {
                print("faxina: imagem de disco indisponível, teste de volume montado não executado")
                return
            }
            defer { _ = try? hdiutil("detach", mount.path, "-force") }
            try write(String(repeating: "a", count: 500_000), to: mount.appendingPathComponent("inside"))

            let size = try RealSizeMeter().measure(tree)

            #expect(size.otherVolumes == 1)
            #expect(size.fileCount == 0)
        }
    }
}
