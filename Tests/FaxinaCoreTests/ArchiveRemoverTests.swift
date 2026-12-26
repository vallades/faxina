import Darwin
import Foundation
import Testing

@testable import FaxinaCore

@Suite struct ArchiveRemoverTests {
    private func setUp(source: String = "home/Projetos/filme") throws -> (ArchiveSandbox, ArchiveCopy) {
        let sandbox = try ArchiveSandbox()
        try sandbox.project()
        try sandbox.files.file("home/Projetos/video.mov", kilobytes: 40)
        let archiver = sandbox.archiver()
        return (sandbox, try archiver.copy(try archiver.review(sandbox.request(source))))
    }

    /// Whatever goes wrong, the original stays whole.
    private func stays(
        _ sandbox: ArchiveSandbox, _ copy: ArchiveCopy, saying reason: String, protected: [String] = [],
        disk: ArchiveVolume? = nil, hooks: ArchiveRemover.Hooks = .init(), sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let text = message { _ = try sandbox.remover(protected: protected, disk: disk, hooks: hooks).moveOriginalToTrash(copy) }
        #expect(text?.contains(reason) == true, "\(text ?? "moveu")", sourceLocation: sourceLocation)
        #expect(sandbox.exists("home/Projetos/filme"), sourceLocation: sourceLocation)
        #expect(sandbox.trashed.isEmpty, sourceLocation: sourceLocation)
    }

    @Test(arguments: ["filme", "video.mov"]) func movesWhatWasCopied(name: String) throws {
        let (sandbox, copy) = try setUp(source: "home/Projetos/" + name)
        defer { sandbox.remove() }
        let before = try sandbox.tree("hd/Arquivo")
        let removal = try sandbox.remover().moveOriginalToTrash(copy)
        #expect(!sandbox.exists("home/Projetos/" + name))
        #expect(sandbox.trashed == [name])
        #expect(removal.trashPath?.hasSuffix(name) == true && removal.historyProblem == nil)
        #expect(try sandbox.tree("hd/Arquivo") == before)
        #expect(try sandbox.history() == [.started, .done, .started, .trashed])
        // The other one did not go along.
        #expect(sandbox.exists("home/Projetos/" + (name == "filme" ? "video.mov" : "filme")))
    }

    @Test func oneByteOnTheDiskIsEnoughToStay() throws {
        let (sandbox, copy) = try setUp()
        defer { sandbox.remove() }
        let file = open(sandbox.path("hd/Arquivo/filme/cenas/cena 1.mov"), O_WRONLY)
        #expect(pwrite(file, "z", 1, 4_500_000) == 1)
        close(file)
        stays(sandbox, copy, saying: "não é igual")
    }

    @Test(arguments: ["filme/vazio", "filme", "filme.faxina.json"]) func whatLeftTheDiskIsEnoughToStay(item: String) throws {
        let (sandbox, copy) = try setUp()
        defer { sandbox.remove() }
        try FileManager.default.removeItem(atPath: sandbox.path("hd/Arquivo/" + item))
        stays(sandbox, copy, saying: "não é igual")
    }

    /// A manifest that agrees with a changed copy proves nothing.
    @Test func anotherManifestIsNotTrusted() throws {
        let (sandbox, copy) = try setUp()
        defer { sandbox.remove() }
        let url = URL(fileURLWithPath: copy.manifestPath)
        var manifest = try JSONDecoder().decode(ArchiveManifest.self, from: Data(contentsOf: url))
        manifest.items.removeAll { $0.path == "filme/vazio" }
        try FileManager.default.removeItem(atPath: sandbox.path("hd/Arquivo/filme/vazio"))
        try manifest.encoded().write(to: url)
        stays(sandbox, copy, saying: "filme.faxina.json")
    }

    @Test func staysWithoutTheDisk() throws {
        let (sandbox, copy) = try setUp()
        defer { sandbox.remove() }
        var other = sandbox.disk
        other.uuid = "2"
        stays(sandbox, copy, saying: "não está ligado", disk: other)
        let none = ArchiveRemover(
            config: sandbox.files.config(), history: sandbox.files.history, trash: sandbox.throwAway,
            home: sandbox.files.home, volume: { _ in nil })
        #expect(message { _ = try none.moveOriginalToTrash(copy) }?.contains("não está ligado") == true)
    }

    @Test func staysWhenTheOriginalChanged() throws {
        let (sandbox, copy) = try setUp()
        defer { sandbox.remove() }
        try sandbox.files.file("home/Projetos/filme/cenas/nova.mov", kilobytes: 1)
        stays(sandbox, copy, saying: "mudou")
        try FileManager.default.removeItem(atPath: sandbox.path("home/Projetos/filme/cenas/nova.mov"))
        // Back to what was copied.
        _ = try sandbox.remover().moveOriginalToTrash(copy)
        #expect(sandbox.trashed == ["filme"])
    }

    enum Moment: CaseIterable { case didVerify, willMove }

    private func at(_ moment: Moment, _ body: @escaping @Sendable () -> Void) -> ArchiveRemover.Hooks {
        moment == .didVerify ? .init(didVerify: body) : .init(willMove: body)
    }

    @Test(arguments: ["roteiro.txt", "novo", "cenas/nova.mov"], Moment.allCases)
    func staysWhenItChangesWhileLooking(item: String, moment: Moment) throws {
        let (sandbox, copy) = try setUp()
        defer { sandbox.remove() }
        let path = sandbox.path("home/Projetos/filme/" + item)
        stays(sandbox, copy, saying: "mudou", hooks: at(moment) { try? Data("x".utf8).write(to: URL(fileURLWithPath: path)) })
    }

    /// Same size, and the date put back.
    @Test(arguments: ["filme/roteiro.txt", "video.mov"], Moment.allCases)
    func staysWhenTheChangeIsHidden(item: String, moment: Moment) throws {
        let (sandbox, copy) = try setUp(source: "home/Projetos/" + item.prefix { $0 != "/" })
        defer { sandbox.remove() }
        let path = sandbox.path("home/Projetos/" + item)
        stays(sandbox, copy, saying: "mudou", hooks: at(moment) {
            var info = stat()
            lstat(path, &info)
            let file = open(path, O_WRONLY)
            pwrite(file, "x", 1, 5)
            futimens(file, [info.st_atimespec, info.st_mtimespec])
            close(file)
        })
        #expect(sandbox.exists("home/Projetos/" + item))
    }

    /// The `Remover` forgives a file with two names for a newer change time, because making
    /// the other name is enough for that. Its content has to be the same all the same.
    @Test func staysWhenAFileWithTwoNamesChangesInSecret() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        let path = sandbox.path("home/Projetos/filme/roteiro.txt")
        #expect(link(path, sandbox.path("home/outro nome.txt")) == 0)
        let archiver = sandbox.archiver()
        let copy = try archiver.copy(try archiver.review(sandbox.request()))
        stays(sandbox, copy, saying: "mudou", hooks: .init(willMove: {
            var info = stat()
            lstat(path, &info)
            let file = open(path, O_WRONLY)
            pwrite(file, "x", 1, 5)
            futimens(file, [info.st_atimespec, info.st_mtimespec])
            close(file)
        }))
    }

    /// Reading everything takes hours, and the copy may go away after it was read.
    @Test(arguments: ["filme", "filme/roteiro.txt", "filme/atalho", "filme/pasta vazia", "filme.faxina.json"], Moment.allCases)
    func staysWhenTheCopyGoesAwayAfterBeingRead(item: String, moment: Moment) throws {
        let (sandbox, copy) = try setUp()
        defer { sandbox.remove() }
        let path = sandbox.path("hd/Arquivo/" + item)
        stays(sandbox, copy, saying: "não é igual", hooks: at(moment) { try? FileManager.default.removeItem(atPath: path) })
    }

    @Test(arguments: Moment.allCases) func staysWhenTheCopyIsCutAfterBeingRead(moment: Moment) throws {
        let (sandbox, copy) = try setUp()
        defer { sandbox.remove() }
        let path = sandbox.path("hd/Arquivo/filme/cenas/cena 1.mov")
        stays(sandbox, copy, saying: "foi mexida", hooks: at(moment) { truncate(path, 0) })
    }

    @Test func looksAtThePlacesAgainAtTheEnd() throws {
        let (sandbox, copy) = try setUp()
        defer { sandbox.remove() }
        // The very copy, on a disk that is another one by then.
        let (disk, gone) = (sandbox.disk, Switch())
        var remover = ArchiveRemover(
            config: sandbox.files.config(), history: sandbox.files.history, trash: sandbox.throwAway,
            home: sandbox.files.home, volume: { _ in gone.isOn ? nil : disk }, hooks: .init(willMove: { gone.isOn = true }))
        #expect(message { _ = try remover.moveOriginalToTrash(copy) }?.contains("não está ligado") == true)

        // Open in another program by then.
        let tail = Process()
        tail.executableURL = URL(fileURLWithPath: "/usr/bin/tail")
        tail.arguments = ["-f", sandbox.path("home/Projetos/filme/roteiro.txt")]
        tail.standardOutput = FileHandle.nullDevice
        remover = sandbox.remover(hooks: .init(willMove: {
            try? tail.run()
            usleep(500_000)
        }))
        defer { if tail.isRunning { tail.terminate() } }
        #expect(message { _ = try remover.moveOriginalToTrash(copy) }?.contains("tail") == true)
        #expect(sandbox.exists("home/Projetos/filme") && sandbox.trashed.isEmpty)
    }

    /// The person opens the copy and the original, as they are told to.
    @Test func lookingInTheFinderDoesNotKeepIt() throws {
        let (sandbox, first) = try setUp()
        defer { sandbox.remove() }
        for folder in ["hd/Arquivo/filme", "home/Projetos/filme", "home/Projetos/filme/cenas"] {
            try sandbox.files.file(folder + "/.DS_Store", kilobytes: 6)
        }
        _ = try sandbox.remover().moveOriginalToTrash(first)
        #expect(sandbox.trashed == ["filme"])
        let archiver = sandbox.archiver()
        let copy = try archiver.copy(try archiver.review(sandbox.request("home/Projetos/video.mov")))
        #expect(setxattr(sandbox.path("home/Projetos/video.mov"), "com.example.aberto", "x", 1, 0, 0) == 0)
        _ = try sandbox.remover().moveOriginalToTrash(copy)
        #expect(sandbox.trashed == ["filme", "video.mov"])
    }

    /// Asked to stop while the whole original was being checked for the last time.
    @Test(arguments: ["filme", "video.mov"]) func stoppingAtTheLastMomentKeepsIt(name: String) async throws {
        let (sandbox, copy) = try setUp(source: "home/Projetos/" + name)
        defer { sandbox.remove() }
        let remover = sandbox.remover(hooks: .init(didStart: { withUnsafeCurrentTask { $0?.cancel() } }))
        await #expect(throws: CancellationError.self) {
            try await Task.detached { _ = try remover.moveOriginalToTrash(copy) }.value
        }
        #expect(sandbox.exists("home/Projetos/" + name) && sandbox.trashed.isEmpty)
        #expect(try sandbox.history() == [.started, .done, .started, .failed])
    }

    /// The `Remover` looks too, for what happens after the last look.
    @Test(arguments: ["filme/cenas/cena 1.mov", "video.mov"]) func staysWhenItChangesAtTheVeryEnd(item: String) throws {
        let (sandbox, copy) = try setUp(source: "home/Projetos/" + item.prefix { $0 != "/" })
        defer { sandbox.remove() }
        let path = sandbox.path("home/Projetos/" + item)
        stays(sandbox, copy, saying: "mudou", hooks: .init(didStart: { truncate(path, 1) }))
        #expect(sandbox.exists("home/Projetos/" + item))
    }

    /// What arrives in the Trash is not what was checked: said so, never hidden.
    @Test func aDoubtfulMoveIsNotCalledAFailure() throws {
        let (sandbox, copy) = try setUp()
        defer { sandbox.remove() }
        let other = sandbox.path("home/Projetos/video.mov")
        let throwAway = sandbox.throwAway
        let removal = try sandbox.remover(trash: { url in
            _ = try throwAway(url)
            return URL(fileURLWithPath: other)
        }).moveOriginalToTrash(copy)
        #expect(removal.doubt != nil && removal.trashPath == nil)
        #expect(try sandbox.history().last == .partial)
    }

    @Test func anotherFolderInItsPlaceStays() throws {
        let (sandbox, copy) = try setUp()
        defer { sandbox.remove() }
        let path = sandbox.path("home/Projetos/filme")
        try FileManager.default.moveItem(atPath: path, toPath: path + " antigo")
        try FileManager.default.copyItem(atPath: path + " antigo", toPath: path)
        stays(sandbox, copy, saying: "mudou")
        try FileManager.default.removeItem(atPath: path)
        #expect(symlink(path + " antigo", path) == 0)
        stays(sandbox, copy, saying: "link simbólico")
    }

    @Test func aFolderProtectedMeanwhileStays() throws {
        let (sandbox, copy) = try setUp()
        defer { sandbox.remove() }
        stays(sandbox, copy, saying: "protegida", protected: ["home/Projetos"])
        stays(sandbox, copy, saying: "protegida", protected: ["home/Projetos/filme/cenas"])
    }

    @Test func anIncompleteCopyNeverLetsTheOriginalGo() throws {
        let (sandbox, whole) = try setUp()
        defer { sandbox.remove() }
        var copy = whole
        copy.isIncomplete = true
        stays(sandbox, copy, saying: "não guardou tudo")
        copy = whole
        copy.review.lossCount = 1
        stays(sandbox, copy, saying: "não guardou tudo")
    }

    @Test func staysWhileInUse() throws {
        let (sandbox, copy) = try setUp()
        defer { sandbox.remove() }
        let tail = Process()
        tail.executableURL = URL(fileURLWithPath: "/usr/bin/tail")
        tail.arguments = ["-f", sandbox.path("home/Projetos/filme/roteiro.txt")]
        tail.standardOutput = FileHandle.nullDevice
        try tail.run()
        defer { tail.terminate() }
        usleep(500_000)
        stays(sandbox, copy, saying: "tail")
    }

    @Test func staysWithoutHistoryOrTrash() throws {
        let (sandbox, copy) = try setUp()
        defer { sandbox.remove() }
        try sandbox.files.folder("historico")
        let silent = sandbox.remover(history: HistoryStore(fileURL: URL(fileURLWithPath: sandbox.path("historico"))))
        #expect(message { _ = try silent.moveOriginalToTrash(copy) }?.contains("histórico") == true)
        struct Full: Error {}
        let full = sandbox.remover(trash: { _ in throw Full() })
        #expect(message { _ = try full.moveOriginalToTrash(copy) } != nil)
        #expect(sandbox.exists("home/Projetos/filme") && sandbox.trashed.isEmpty)
        #expect(try sandbox.history() == [.started, .done, .started, .failed])
    }

    @Test func canBeCancelledWhileReading() async throws {
        let (sandbox, copy) = try setUp()
        defer { sandbox.remove() }
        let remover = sandbox.remover()
        await #expect(throws: CancellationError.self) {
            try await Task.detached {
                _ = try remover.moveOriginalToTrash(copy) { _ in withUnsafeCurrentTask { $0?.cancel() } }
            }.value
        }
        #expect(sandbox.exists("home/Projetos/filme") && sandbox.trashed.isEmpty)
    }
}

private final class Switch: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isOn: Bool {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}
