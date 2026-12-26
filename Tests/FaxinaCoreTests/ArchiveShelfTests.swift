import Darwin
import Foundation
import Testing

@testable import FaxinaCore

@Suite struct ArchiveResumeTests {
    /// Stops the copy when `path`, inside the item, is about to be written for the
    /// `piece`-th time, as if the disk had been unplugged.
    private func stopped(_ sandbox: ArchiveSandbox, at path: String, piece: Int = 1) throws -> ArchiveRequest {
        let count = CallCount()
        let archiver = sandbox.archiver(hooks: .init(willWrite: {
            $0 == "filme/" + path && count.next() == piece ? EIO : 0
        }))
        let review = try archiver.review(sandbox.request())
        #expect(throws: ArchiveError.self) { _ = try archiver.copy(review) }
        guard let id = sandbox.mark() else { throw CocoaError(.fileNoSuchFile) }
        #expect(throws: ArchiveError.leftover(review.workFolder, id: id)) { try archiver.review(sandbox.request()) }
        var request = sandbox.request()
        request.resuming = id
        return request
    }

    private func file(_ path: String) -> String { "hd/Arquivo/filme.copiando/filme/" + path }

    @Test func goesOnFromWhereItStopped() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        let before = try sandbox.tree("home/Projetos/filme")
        // The first file is 5000 KB, copied in two pieces.
        let request = try stopped(sandbox, at: "cenas/cena 1.mov", piece: 2)
        #expect(try Data(contentsOf: URL(fileURLWithPath: sandbox.path(file("cenas/cena 1.mov")))).count == 4 << 20)

        let written = Written()
        let archiver = sandbox.archiver(hooks: .init(willWrite: { written.add($0); return 0 }))
        let review = try archiver.review(request)
        #expect(review.alreadyThere >= 4 << 20 && review.alreadyThere < review.size)
        let copy = try archiver.copy(review)
        #expect(copy.id == request.resuming && !copy.isIncomplete)
        // Only the piece that was missing.
        #expect(written.all.filter { $0 == "filme/cenas/cena 1.mov" }.count == 1)
        #expect(try sandbox.tree("hd/Arquivo/filme") == before)
        #expect(try sandbox.tree("home/Projetos/filme") == before)
        #expect(!sandbox.exists("hd/Arquivo/filme.copiando"))
        // The fork and the tag of a file that is written after the pause.
        #expect(getxattr(sandbox.path("hd/Arquivo/filme/roteiro.txt"), XATTR_RESOURCEFORK_NAME, nil, 0, 0, 0) == 4)
    }

    @Test func whatIsWholeIsNotWrittenAgain() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        // Everything was copied and checked, and the names were taken at the end.
        let taken = sandbox.path("hd/Arquivo/filme.faxina.json")
        var archiver = sandbox.archiver(hooks: .init(willPublish: {
            try? Data("meu".utf8).write(to: URL(fileURLWithPath: taken))
        }))
        let first = try archiver.review(sandbox.request())
        #expect(throws: ArchiveError.self) { _ = try archiver.copy(first) }
        try FileManager.default.removeItem(atPath: taken)
        var request = sandbox.request()
        request.resuming = sandbox.mark()
        let written = Written()
        archiver = sandbox.archiver(hooks: .init(willWrite: { written.add($0); return 0 }))
        let review = try archiver.review(request)
        #expect(review.alreadyThere == review.size)
        _ = try archiver.copy(review)
        #expect(written.all.isEmpty)
        #expect(try sandbox.tree("hd/Arquivo/filme") == sandbox.tree("home/Projetos/filme"))
    }

    /// Room made by the disk and never written.
    @Test func zerosAtTheEndAreWrittenOver() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        let request = try stopped(sandbox, at: "cenas/cena 1.mov", piece: 2)
        let path = sandbox.path(file("cenas/cena 1.mov"))
        #expect(truncate(path, 1_000_003) == 0 && truncate(path, 4_900_000) == 0)
        let archiver = sandbox.archiver()
        _ = try archiver.copy(try archiver.review(request))
        #expect(try sandbox.tree("hd/Arquivo/filme") == sandbox.tree("home/Projetos/filme"))
    }

    /// Someone opened the unfinished copy and saved something there, or the original is
    /// another one by now.
    @Test(arguments: ["começo", "fim", "maior"]) func neverWritesOverOtherContent(place: String) throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        let request = try stopped(sandbox, at: "cenas/cena 1.mov", piece: 2)
        let path = sandbox.path(file("cenas/cena 1.mov"))
        let descriptor = open(path, O_WRONLY)
        let offset: off_t = ["começo": 10, "fim": (4 << 20) - 3, "maior": 6_000_000][place]!
        #expect(pwrite(descriptor, "abc", 3, offset) == 3)
        close(descriptor)
        let before = try Data(contentsOf: URL(fileURLWithPath: path))
        let archiver = sandbox.archiver()
        let review = try archiver.review(request)
        #expect(message { _ = try archiver.copy(review) }?.contains("Nada foi regravado") == true)
        #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == before)
        #expect(!sandbox.exists("hd/Arquivo/filme") && sandbox.exists("home/Projetos/filme/roteiro.txt"))
    }

    @Test func refusesALinkInPlaceOfAFile() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        let request = try stopped(sandbox, at: "roteiro.txt")
        let path = sandbox.path(file("cenas/cena 1.mov"))
        try sandbox.files.file("hd/outro.mov", kilobytes: 1)
        try FileManager.default.removeItem(atPath: path)
        #expect(symlink(sandbox.path("hd/outro.mov"), path) == 0)
        let archiver = sandbox.archiver()
        let review = try archiver.review(request)
        #expect(throws: ArchiveError.self) { _ = try archiver.copy(review) }
        #expect(try Data(contentsOf: URL(fileURLWithPath: sandbox.path("hd/outro.mov"))).count == 1024)
    }

    @Test func refusesWhatIsNotOfTheOriginal() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        let request = try stopped(sandbox, at: "roteiro.txt")
        try sandbox.files.file(file(".DS_Store"), kilobytes: 1)
        _ = try sandbox.archiver().review(request)
        try sandbox.files.file(file("cenas/minha nota.txt"), kilobytes: 1)
        #expect(message { _ = try sandbox.archiver().review(request) }?.contains("minha nota.txt") == true)
    }

    @Test func onlyGoesOnWithItsOwnCopy() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        var request = sandbox.request()
        request.resuming = UUID().uuidString
        #expect(throws: ArchiveError.self) { try sandbox.archiver().review(request) }
        // A folder with that name that Faxina did not make.
        try sandbox.files.folder("hd/Arquivo/filme.copiando")
        #expect(throws: ArchiveError.leftover(sandbox.path("hd/Arquivo/filme.copiando"), id: nil)) {
            try sandbox.archiver().review(sandbox.request())
        }
        #expect(throws: ArchiveError.self) { try sandbox.archiver().review(request) }
        // Swapped after the question.
        try FileManager.default.removeItem(atPath: sandbox.path("hd/Arquivo/filme.copiando"))
        request = try stopped(sandbox, at: "roteiro.txt")
        let review = try sandbox.archiver().review(request)
        try FileManager.default.moveItem(
            atPath: sandbox.path("hd/Arquivo/filme.copiando"), toPath: sandbox.path("hd/Arquivo/outra"))
        try sandbox.files.folder("hd/Arquivo/filme.copiando")
        #expect(throws: ArchiveError.self) { _ = try sandbox.archiver().copy(review) }
        #expect(try sandbox.tree("hd/Arquivo/filme.copiando").isEmpty)
    }

    @Test func whatIsThereDoesNotNeedRoomAgain() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        let request = try stopped(sandbox, at: "roteiro.txt")
        var disk = sandbox.disk
        disk.free = 202_000_000
        #expect(throws: ArchiveError.self) { try sandbox.archiver(disk: disk).review(sandbox.request(name: "outro")) }
        _ = try sandbox.archiver(disk: disk).review(request)
    }
}

@Suite struct ArchiveShelfTests {
    private func shelf(_ sandbox: ArchiveSandbox, _ disk: ArchiveVolume? = nil) -> ArchiveShelf {
        let disk = disk ?? sandbox.disk
        return ArchiveShelf(volume: { _ in disk })
    }

    /// Copied, and written down as the app does.
    private func archived(_ sandbox: ArchiveSandbox) throws -> ArchiveRecord {
        try sandbox.project()
        let archiver = sandbox.archiver()
        let review = try archiver.review(sandbox.request())
        let copy = try archiver.copy(review)
        var record = ArchiveRecord(id: copy.id, review: review)
        record.finish(copy)
        return record
    }

    @Test func verifiesYearsLater() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        let record = try archived(sandbox)
        #expect(record.folder == "Arquivo" && record.diskName == "HD")
        #expect(try shelf(sandbox).verify(record, on: sandbox.path("hd")) == .matches)
        // The disk comes back with another number, at another place.
        try FileManager.default.moveItem(atPath: sandbox.path("hd"), toPath: sandbox.path("hd 1"))
        var disk = sandbox.disk
        (disk.device, disk.path) = (5, sandbox.path("hd 1"))
        #expect(try shelf(sandbox, disk).verify(record, on: sandbox.path("hd 1")) == .matches)
    }

    @Test func saysWhatIsDifferent() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        let record = try archived(sandbox)
        let path = sandbox.path("hd/Arquivo/filme/cenas/cena 1.mov")
        let file = open(path, O_WRONLY)
        #expect(pwrite(file, "x", 1, 3_000_000) == 1)
        close(file)
        func differs(_ text: String) throws {
            guard case .differs(let reason) = try shelf(sandbox).verify(record, on: sandbox.path("hd")) else {
                Issue.record("igual")
                return
            }
            #expect(reason.contains(text), "\(reason)")
        }
        try differs("cena 1.mov")
        try FileManager.default.removeItem(atPath: path)
        try differs("cena 1.mov")
        try Data("{}".utf8).write(to: URL(fileURLWithPath: sandbox.path("hd/Arquivo/filme.faxina.json")))
        try differs("filme.faxina.json")
        try FileManager.default.moveItem(atPath: sandbox.path("hd/Arquivo"), toPath: sandbox.path("hd/Outra"))
        try differs("não está mais no HD")
    }

    /// Not finding the disk says nothing about the copy.
    @Test func anotherDiskIsNotADifference() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        let record = try archived(sandbox)
        var disk = sandbox.disk
        disk.uuid = "2"
        #expect(throws: ArchiveError.self) { try shelf(sandbox, disk).verify(record, on: sandbox.path("hd")) }
        #expect(throws: ArchiveError.self) { try shelf(sandbox).verify(record, on: sandbox.path("nada")) }
        var unnamed = record
        unnamed.diskUUID = nil
        disk.uuid = nil
        #expect(throws: ArchiveError.self) { try shelf(sandbox, disk).verify(unnamed, on: sandbox.path("hd")) }
        // Unplugged while reading.
        let (calls, real) = (CallCount(), sandbox.disk)
        let going = ArchiveShelf(volume: { _ in calls.next() > 2 ? nil : real })
        try FileManager.default.removeItem(atPath: sandbox.path("hd/Arquivo/filme/roteiro.txt"))
        #expect(throws: ArchiveError.self) { try going.verify(record, on: sandbox.path("hd")) }
    }

    @Test func theOriginalCanGoLater() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        let record = try archived(sandbox)
        // Tagged since then: not a change of content.
        #expect(chmod(sandbox.path("home/Projetos/filme/roteiro.txt"), 0o600) == 0)
        let copy = try shelf(sandbox).copy(of: record, on: sandbox.path("hd"))
        _ = try sandbox.remover().moveOriginalToTrash(copy)
        #expect(!sandbox.exists("home/Projetos/filme") && sandbox.trashed == ["filme"])
    }

    /// Same size and date as the one that was copied.
    @Test func anotherContentKeepsTheOriginal() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        let record = try archived(sandbox)
        let path = sandbox.path("home/Projetos/filme/roteiro.txt")
        var info = stat()
        #expect(lstat(path, &info) == 0)
        let file = open(path, O_WRONLY)
        #expect(pwrite(file, "x", 1, 5) == 1)
        #expect(futimens(file, [info.st_atimespec, info.st_mtimespec]) == 0)
        close(file)
        let copy = try shelf(sandbox).copy(of: record, on: sandbox.path("hd"))
        #expect(message { _ = try sandbox.remover().moveOriginalToTrash(copy) }?.contains("roteiro.txt") == true)
        #expect(sandbox.exists("home/Projetos/filme/roteiro.txt") && sandbox.trashed.isEmpty)
    }

    @Test func whatCannotGoLater() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        let record = try archived(sandbox)
        func refused(_ record: ArchiveRecord, _ disk: ArchiveVolume? = nil) {
            #expect(throws: ArchiveError.self) { try shelf(sandbox, disk).copy(of: record, on: sandbox.path("hd")) }
        }
        var other = record
        other.isIncomplete = true
        refused(other)
        other = record
        other.finishedAt = nil
        refused(other)
        other = record
        other.removedAt = Date()
        refused(other)
        other = record
        other.source = sandbox.path("home/Projetos/nada")
        refused(other)
        other = record
        other.folder = "../hd/Arquivo"
        refused(other)
        var disk = sandbox.disk
        disk.isExternal = false
        refused(record, disk)
        disk = sandbox.disk
        disk.isDiskImage = true
        refused(record, disk)
    }
}

@Suite struct ArchiveStoreTests {
    @Test func keepsTheList() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        let store = ArchiveStore(fileURL: URL(fileURLWithPath: sandbox.path("faxina/archives.json")))
        #expect(try store.load().isEmpty)
        let review = try sandbox.archiver().review(sandbox.request())
        var one = ArchiveRecord(id: "a", review: review, startedAt: Date(timeIntervalSince1970: 100))
        let two = ArchiveRecord(id: "b", review: review, startedAt: Date(timeIntervalSince1970: 200))
        try store.save(one)
        try store.save(two)
        one.problem = "algo"
        try store.save(one)
        #expect(try store.load() == [two, one])
        try store.forget("b")
        #expect(try store.load() == [one])
        var info = stat()
        #expect(stat(store.fileURL.path, &info) == 0 && info.st_mode & 0o777 == 0o600)

        // One that cannot be read is never replaced.
        for text in ["{}", "nada", #"{"version": 2, "archives": []}"#] {
            try Data(text.utf8).write(to: store.fileURL)
            #expect(throws: ArchiveStoreError.self) { try store.load() }
            #expect(throws: ArchiveStoreError.self) { try store.save(one) }
            #expect(try Data(contentsOf: store.fileURL) == Data(text.utf8))
        }
        try FileManager.default.removeItem(at: store.fileURL)
        #expect(symlink(sandbox.path("home/Projetos/filme/roteiro.txt"), store.fileURL.path) == 0)
        #expect(throws: ArchiveStoreError.self) { try store.save(one) }
    }
}

private final class Written: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: [String] = []
    func add(_ path: String) { lock.withLock { paths.append(path) } }
    var all: [String] { lock.withLock { paths } }
}
