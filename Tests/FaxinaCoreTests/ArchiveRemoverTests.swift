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

    @Test(arguments: ["roteiro.txt", "novo"]) func staysWhenItChangesWhileLooking(item: String) throws {
        let (sandbox, copy) = try setUp()
        defer { sandbox.remove() }
        let path = sandbox.path("home/Projetos/filme/" + item)
        for hooks in [
            ArchiveRemover.Hooks(didVerify: { try? Data("x".utf8).write(to: URL(fileURLWithPath: path)) }),
            ArchiveRemover.Hooks(willMove: { try? Data("y".utf8).write(to: URL(fileURLWithPath: path)) }),
        ] { stays(sandbox, copy, saying: "mudou", hooks: hooks) }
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
