import Foundation
import Testing

@testable import FaxinaCore

/// Always with a fake home and fake disks: the real Trash is never read.
@Suite struct TrashScannerTests {
    private func scan(_ box: FileSandbox, protected: [String] = [], volumes: [String] = []) -> [TrashSummary] {
        TrashScanner(
            config: box.config(protected: protected), home: box.home,
            volumes: volumes.map { URL(fileURLWithPath: box.path($0), isDirectory: true) }
        ).scan()
    }

    @Test func measuresWhatIsInsideAndCountsTheItemsOnTop() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.file("home/.Trash/a.mov", kilobytes: 400)
        try box.file("home/.Trash/folder/b.mov", kilobytes: 200)
        try box.file("home/.Trash/folder/c.mov", kilobytes: 200)
        try box.file("home/.Trash/.DS_Store", kilobytes: 4)

        let found = scan(box)

        #expect(found.count == 1 && found[0].volume == nil)
        guard case .read(let size, 2, false) = found[0].content else {
            Issue.record("\(found)")
            return
        }
        #expect(size >= 800 * 1024 && size < 900 * 1024)
        #expect(box.exists("home/.Trash/folder/c.mov"))
    }

    @Test(arguments: ["missing", "nothing", "leftover"])
    func anEmptyTrashTakesNothing(_ state: String) throws {
        let box = try FileSandbox()
        defer { box.remove() }
        if state != "missing" { try box.folder("home/.Trash") }
        if state == "leftover" { try box.file("home/.Trash/.DS_Store", kilobytes: 8) }

        #expect(scan(box).map(\.content) == [.read(size: 0, items: 0, incomplete: false)])
    }

    @Test func eachDiskHasItsOwn() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.file("disk/.Trashes/\(getuid())/x.mov", kilobytes: 300)
        // Of someone else.
        try box.file("disk/.Trashes/1/other.mov", kilobytes: 300)
        try box.folder("other-disk")

        let found = scan(box, volumes: ["disk", "other-disk", "not-there"])

        #expect(found.map(\.volume) == [nil, "disk"])
        guard case .read(let size, 1, false) = found[1].content else {
            Issue.record("\(found)")
            return
        }
        #expect(size < 400 * 1024)
    }

    @Test(arguments: ["home/.Trash", "home"])
    func aProtectedOneIsNotRead(_ protected: String) throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.file("home/.Trash/a.mov")
        #expect(scan(box, protected: [protected]).map(\.content) == [.protected])
    }

    @Test func aLinkIsNotFollowed() throws {
        let box = try FileSandbox()
        defer { box.remove() }
        try box.file("elsewhere/a.mov")
        try FileManager.default.createSymbolicLink(
            atPath: box.path("home/.Trash"), withDestinationPath: box.path("elsewhere"))
        #expect(scan(box).map(\.content) == [.unreadable])
    }

    @Test func saysWhenItCouldNotReadEverything() throws {
        let box = try FileSandbox()
        defer {
            for folder in ["home/.Trash", "home/.Trash/closed"] { chmod(box.path(folder), 0o755) }
            box.remove()
        }
        try box.file("home/.Trash/closed/a.mov")
        chmod(box.path("home/.Trash/closed"), 0)
        guard case .read(_, 1, true) = scan(box)[0].content else {
            Issue.record("incomplete")
            return
        }
        // As the system answers without Full Disk Access.
        chmod(box.path("home/.Trash"), 0)
        #expect(scan(box).map(\.content) == [.unreadable])
    }
}
