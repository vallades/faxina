import Darwin
import Foundation
import Testing

@testable import FaxinaCore

/// A fake home and, beside it, a folder that poses as the external disk.
struct ArchiveSandbox {
    let files: FileSandbox

    init() throws {
        files = try FileSandbox()
        for folder in ["home/Projetos", "hd/Arquivo", "lixeira"] { try files.folder(folder) }
    }

    func remove() { files.remove() }
    func path(_ relative: String) -> String { files.path(relative) }
    func exists(_ relative: String) -> Bool { files.exists(relative) }

    var disk: ArchiveVolume {
        ArchiveVolume(
            path: path("hd"), name: "HD", format: "apfs", uuid: "1", device: 999_999, blockSize: 4096,
            free: 1_000_000_000_000)
    }

    func archiver(
        protected: [String] = [], disk: ArchiveVolume? = nil, inUse: InUseGuard = InUseGuard(),
        history: HistoryStore? = nil, hooks: ArchiveCopier.Hooks = .init(), flushing: Bool = false
    ) -> Archiver {
        let disk = disk ?? self.disk
        // Flushing the disk of the Mac takes seconds. One test does it for real.
        var hooks = hooks
        if !flushing { hooks.sync = { _ in 0 } }
        return Archiver(
            config: files.config(protected: protected), history: history ?? files.history, inUse: inUse,
            home: files.home, volume: { _ in disk }, hooks: hooks)
    }

    /// A Trash of its own, where things keep their names.
    var throwAway: Remover.Trash {
        let folder = path("lixeira")
        return { url in
            let place = URL(fileURLWithPath: folder + "/" + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: place)
            return place
        }
    }

    var trashed: [String] { (try? FileManager.default.contentsOfDirectory(atPath: path("lixeira")).sorted()) ?? [] }

    func remover(
        protected: [String] = [], disk: ArchiveVolume? = nil, history: HistoryStore? = nil,
        trash: Remover.Trash? = nil, hooks: ArchiveRemover.Hooks = .init()
    ) -> ArchiveRemover {
        let disk = disk ?? self.disk
        return ArchiveRemover(
            config: files.config(protected: protected), history: history ?? files.history, trash: trash ?? throwAway,
            home: files.home, volume: { _ in disk }, hooks: hooks)
    }

    func request(_ source: String = "home/Projetos/filme", name: String? = nil) -> ArchiveRequest {
        ArchiveRequest(source: path(source), folder: path("hd/Arquivo"), name: name)
    }

    /// A project with a bit of everything.
    func project() throws {
        try files.file("home/Projetos/filme/cenas/cena 1.mov", kilobytes: 5000, byte: 1)
        try files.file("home/Projetos/filme/cenas/ação.mov", kilobytes: 30, byte: 2)
        try files.file("home/Projetos/filme/roteiro.txt", kilobytes: 1, byte: 3)
        try Data().write(to: URL(fileURLWithPath: path("home/Projetos/filme/vazio")))
        try files.folder("home/Projetos/filme/pasta vazia")
        try files.folder("home/Projetos/filme/.oculta")
        try Data("x".utf8).write(to: URL(fileURLWithPath: path("home/Projetos/filme/.oculta/a")))
        #expect(symlink("cenas/ação.mov", path("home/Projetos/filme/atalho")) == 0)
        #expect(setxattr(path("home/Projetos/filme/roteiro.txt"), "com.apple.metadata:_kMDItemUserTags", "tag", 3, 0, 0) == 0)
        #expect(setxattr(path("home/Projetos/filme/roteiro.txt"), XATTR_RESOURCEFORK_NAME, "fork", 4, 0, 0) == 0)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_600_000_000)],
            ofItemAtPath: path("home/Projetos/filme/roteiro.txt"))
    }

    /// Every path below `folder`, with its content, link target, size and dates.
    func tree(_ folder: String) throws -> [String: String] {
        var result: [String: String] = [:]
        let root = path(folder)
        for case let name as String in try #require(FileManager.default.enumerator(atPath: root)) {
            let full = root + "/" + name
            let key = name.precomposedStringWithCanonicalMapping
            var info = stat()
            #expect(lstat(full, &info) == 0)
            switch info.st_mode & S_IFMT {
            case S_IFLNK: result[key] = "-> " + (try FileManager.default.destinationOfSymbolicLink(atPath: full))
            case S_IFDIR: result[key] = "pasta"
            default:
                let data = try Data(contentsOf: URL(fileURLWithPath: full))
                result[key] = "\(data.count) \(data.hashValue) \(info.st_mtimespec.tv_sec)"
            }
        }
        return result
    }

    /// Of the copy that did not end.
    func mark(_ name: String = "filme") -> String? {
        let folder = open(path("hd/Arquivo/\(name).copiando"), O_RDONLY)
        defer { close(folder) }
        return ArchiveCheck.mark(on: folder)
    }

    func history() throws -> [HistoryEntry.Outcome] { try files.history.entries().map(\.outcome) }
}

func message(_ body: () throws -> Void) -> String? {
    do {
        try body()
        return nil
    } catch { return error.localizedDescription }
}

@Suite struct ArchiveCheckTests {
    @Test func countsWhatWouldGo() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        let before = try sandbox.tree("home")
        let review = try sandbox.archiver().review(sandbox.request())
        #expect(review.files == 5)
        #expect(review.folders == 4)
        #expect(review.links == 1)
        #expect(review.size == (5000 + 30 + 1) * 1024 + 1)
        #expect(!review.isIncomplete)
        #expect(review.outsideLinks.isEmpty)
        #expect(review.destination == sandbox.path("hd/Arquivo/filme"))
        // Only read.
        #expect(try sandbox.tree("home") == before)
        #expect(try sandbox.tree("hd/Arquivo").isEmpty)
        #expect(try sandbox.history().isEmpty)
    }

    @Test(arguments: [
        ("home", "pessoal"), ("home/Documents", "inteira"), ("home/Library/Coisa", "sistema"),
        ("home/.oculta/x", "oculto"), ("home/Jogo.app", "Desinstalar"), ("home/Jogo.app/Contents", "inteiro"),
        ("home/Fotos.photoslibrary", "biblioteca"), ("fora", "pasta pessoal"), ("home/Projetos/nada", "ler"),
        ("home/link/filme", "simbólico"), ("home/link", "simbólico"),
    ])
    func refusesWhatIsNotToBeMoved(source: String, reason: String) throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        for folder in [
            "home/Documents", "home/Library/Coisa", "home/.oculta/x", "home/Jogo.app/Contents",
            "home/Fotos.photoslibrary", "fora", "home/Projetos/filme",
        ] { try sandbox.files.folder(folder) }
        #expect(symlink(sandbox.path("home/Projetos"), sandbox.path("home/link")) == 0)
        let text = message { _ = try sandbox.archiver().review(sandbox.request(source, name: "x")) }
        #expect(text?.contains(reason) == true, "\(text ?? "aceitou")")
    }

    @Test func refusesTheProtected() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        for protected in ["home/Projetos", "home/PROJETOS/filme", "home/Projetos/filme/cenas", "home/Projetos/filme/nova"] {
            let text = message { _ = try sandbox.archiver(protected: [protected]).review(sandbox.request()) }
            #expect(text?.contains("protegid") == true, "\(protected): \(text ?? "aceitou")")
        }
        let text = message { _ = try sandbox.archiver(protected: ["hd"]).review(sandbox.request()) }
        #expect(text?.contains("HD está protegida") == true)
        // Protected through a link from elsewhere.
        #expect(symlink(sandbox.path("home/Projetos/filme/cenas"), sandbox.path("home/apelido")) == 0)
        #expect(message { _ = try sandbox.archiver(protected: ["home/apelido"]).review(sandbox.request()) } != nil)
    }

    @Test func refusesDisksThatCannotKeepIt() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        func reason(_ change: (inout ArchiveVolume) -> Void) -> String {
            var disk = sandbox.disk
            change(&disk)
            return message { _ = try sandbox.archiver(disk: disk).review(sandbox.request()) } ?? "aceitou"
        }
        var home = stat()
        #expect(stat(sandbox.path("home"), &home) == 0)
        #expect(reason { $0.isLocal = false }.contains("rede"))
        #expect(reason { $0.isDiskImage = true; $0.isExternal = false }.contains("imagem de disco"))
        #expect(reason { $0.isExternal = false }.contains("disco do Mac"))
        #expect(reason { $0.isReadOnly = true }.contains("gravar"))
        #expect(reason { $0.format = "ntfs" }.contains("ntfs"))
        #expect(reason { $0.device = UInt64(home.st_dev) }.contains("já está nesse disco"))
        #expect(reason { $0.free = 5_000_000 }.contains("Não cabe"))
        #expect(reason { $0.largestFile = 1_000_000 }.contains("cena 1.mov"))
        let unknown = Archiver(
            config: sandbox.files.config(), history: sandbox.files.history, home: sandbox.files.home, volume: { _ in nil })
        #expect(message { _ = try unknown.review(sandbox.request()) }?.contains("identificar") == true)
    }

    @Test func theDiskOfTheMacIsNeverTaken() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        let real = Archiver(config: sandbox.files.config(), history: sandbox.files.history, home: sandbox.files.home)
        // The machine that runs this may itself have a disk that is a file.
        let reason = message { _ = try real.review(sandbox.request()) }
        #expect(reason?.contains("disco do Mac") == true || reason?.contains("imagem de disco") == true)
        let folder = open(sandbox.path("hd"), O_RDONLY)
        defer { close(folder) }
        let volume = try #require(ArchiveVolume.read(folder))
        #expect(volume.isLocal)
        #expect(volume.free > 0)
    }

    @Test(arguments: ["", ".", "..", ".oculto", "a/b", "a\nb", String(repeating: "ã", count: 90)])
    func refusesNames(name: String) throws {
        #expect(ArchiveCheck.refusal(name: name) != nil)
    }

    @Test func refusesATakenName() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        try sandbox.files.file("hd/Arquivo/filme", kilobytes: 1)
        #expect(throws: ArchiveError.nameTaken("filme")) { try sandbox.archiver().review(sandbox.request()) }
        _ = try sandbox.archiver().review(sandbox.request(name: "filme 2"))
        try sandbox.files.file("hd/Arquivo/filme 2.faxina.json", kilobytes: 1)
        #expect(throws: ArchiveError.nameTaken("filme 2.faxina.json")) {
            try sandbox.archiver().review(sandbox.request(name: "filme 2"))
        }
        #expect(symlink("/nada", sandbox.path("hd/Arquivo/filme 3")) == 0)
        #expect(throws: ArchiveError.nameTaken("filme 3")) {
            try sandbox.archiver().review(sandbox.request(name: "filme 3"))
        }
    }

    @Test func refusesWhatIsOpen() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        let tail = Process()
        tail.executableURL = URL(fileURLWithPath: "/usr/bin/tail")
        tail.arguments = ["-f", sandbox.path("home/Projetos/filme/roteiro.txt")]
        tail.standardOutput = FileHandle.nullDevice
        try tail.run()
        defer { tail.terminate() }
        usleep(500_000)
        #expect(message { _ = try sandbox.archiver().review(sandbox.request()) }?.contains("tail") == true)
        let broken = InUseGuard(executableURL: URL(fileURLWithPath: "/usr/bin/false"))
        #expect(message { _ = try sandbox.archiver(inUse: broken).review(sandbox.request()) }?.contains("em uso") == true)
    }

    @Test func refusesTheLibrariesOfApps() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        for folder in ["home/Projetos/filme/Fotos.photoslibrary", "hd/Backups.backupdb/x", "hd/Fotos.photoslibrary/x"] {
            try sandbox.files.folder(folder)
        }
        #expect(message { _ = try sandbox.archiver().review(sandbox.request()) }?.contains("biblioteca") == true)
        try FileManager.default.removeItem(atPath: sandbox.path("home/Projetos/filme/Fotos.photoslibrary"))
        for folder in ["hd/Backups.backupdb/x", "hd/Fotos.photoslibrary/x"] {
            let request = ArchiveRequest(source: sandbox.path("home/Projetos/filme"), folder: sandbox.path(folder))
            #expect(message { _ = try sandbox.archiver().review(request) }?.contains("é de um app") == true)
        }
    }

    /// Where attributes live in `._` files, those follow the copy over whatever is there.
    @Test(arguments: ["._filme", "._filme.faxina.json", "._filme.copiando"])
    func refusesTheNameOfACompanion(name: String) throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        try sandbox.files.file("hd/Arquivo/" + name, kilobytes: 1)
        _ = try sandbox.archiver().review(sandbox.request())
        var disk = sandbox.disk
        disk.format = "exfat"
        #expect(throws: ArchiveError.self) { try sandbox.archiver(disk: disk).review(sandbox.request()) }
    }

    /// exFAT and FAT32 would give it back as a link.
    @Test func refusesAFileWrittenLikeALink() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        let text = "XSym\n0004\n" + String(repeating: " ", count: 1057)
        try Data(text.utf8).write(to: URL(fileURLWithPath: sandbox.path("home/Projetos/filme/parece")))
        _ = try sandbox.archiver().review(sandbox.request())
        var disk = sandbox.disk
        disk.format = "exfat"
        #expect(message { _ = try sandbox.archiver(disk: disk).review(sandbox.request()) }?.contains("parece") == true)
    }

    @Test func countsTheNameInTheLengthOfThePath() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        let part = String(repeating: "p", count: 200)
        // Created one inside the other: the whole path is longer than a call accepts.
        try sandbox.files.folder("home/Projetos/fundo")
        var folder = open(sandbox.path("home/Projetos/fundo"), O_RDONLY)
        for _ in 0..<4 {
            #expect(mkdirat(folder, part, 0o700) == 0)
            let next = openat(folder, part, O_RDONLY)
            close(folder)
            folder = next
        }
        close(folder)
        _ = try sandbox.archiver().review(sandbox.request("home/Projetos/fundo"))
        let long = sandbox.request("home/Projetos/fundo", name: String(repeating: "n", count: 240))
        #expect(message { _ = try sandbox.archiver().review(long) }?.contains("longo demais") == true)
    }

    @Test func refusesWhatIsNotAFile() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        #expect(mkfifo(sandbox.path("home/Projetos/filme/cano"), 0o600) == 0)
        #expect(message { _ = try sandbox.archiver().review(sandbox.request()) }?.contains("cano") == true)
    }

    @Test func refusesWhatCannotBeRead() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        let secret = sandbox.path("home/Projetos/filme/roteiro.txt")
        #expect(chmod(secret, 0) == 0)
        #expect(message { _ = try sandbox.archiver().review(sandbox.request()) }?.contains("roteiro.txt") == true)
        #expect(chmod(secret, 0o600) == 0)
    }

    @Test(arguments: [
        ("/Users/x", "a/l", true), ("../b", "a/l", false), ("../../b", "a/l", true), ("b", "l", false),
        ("..", "l", true), ("../x", "", true), ("c/../../b", "a/l", false),
    ])
    func noticesLinksThatLeadOut(target: String, link: String, leadsOut: Bool) {
        #expect(ArchiveCheck.leadsOut(target, from: link) == leadsOut)
    }

    @Test func listsWhatIsLost() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        #expect(symlink("../../outro", sandbox.path("home/Projetos/filme/fora")) == 0)
        var disk = sandbox.disk
        disk.format = "exfat"
        var review = try sandbox.archiver(disk: disk).review(sandbox.request())
        #expect(review.outsideLinks == ["fora"])
        #expect(review.losses == ["roteiro.txt"])
        #expect(review.isIncomplete)
        disk.format = "apfs"
        #expect(try !sandbox.archiver(disk: disk).review(sandbox.request()).isIncomplete)
        disk.keepsLinks = false
        review = try sandbox.archiver(disk: disk).review(sandbox.request())
        #expect(review.isIncomplete)
    }
}

@Suite struct ArchiverTests {
    @Test func copiesEverythingAndLeavesTheOriginal() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        let before = try sandbox.tree("home")
        let archiver = sandbox.archiver(flushing: true)
        let steps = Steps()
        let copy = try archiver.copy(try archiver.review(sandbox.request())) { steps.add($0) }

        #expect(try sandbox.tree("home") == before)
        #expect(try sandbox.tree("hd/Arquivo/filme") == sandbox.tree("home/Projetos/filme"))
        #expect(copy.withoutAttributes == 0)
        #expect(copy.historyProblem == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: sandbox.path("hd/Arquivo")).sorted()
            == ["filme", "filme.faxina.json"])
        #expect(try sandbox.history() == [.started, .done])

        let text = sandbox.path("hd/Arquivo/filme/roteiro.txt")
        #expect(getxattr(text, "com.apple.metadata:_kMDItemUserTags", nil, 0, 0, 0) == 3)
        #expect(getxattr(text, XATTR_RESOURCEFORK_NAME, nil, 0, 0, 0) == 4)
        // Written once and read back once, never going back.
        let all = steps.all
        #expect(all.last?.done == copy.review.size * 2)
        #expect(all.allSatisfy { $0.total == copy.review.size * 2 })
        #expect(zip(all, all.dropFirst()).allSatisfy { $0.done <= $1.done })
    }

    @Test func theManifestTellsNothingOfTheMac() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        #expect(symlink(sandbox.path("home/Projetos"), sandbox.path("home/Projetos/filme/absoluto")) == 0)
        let archiver = sandbox.archiver()
        let copy = try archiver.copy(try archiver.review(sandbox.request(name: "Filme final")))
        let data = try Data(contentsOf: URL(fileURLWithPath: copy.manifestPath))
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.contains(sandbox.files.base))
        #expect(!text.contains("home"))
        let manifest = try JSONDecoder().decode(ArchiveManifest.self, from: data)
        #expect(manifest.items.count == copy.review.files + copy.review.folders + copy.review.links)
        #expect(manifest.items.allSatisfy { $0.path == "Filme final" || $0.path.hasPrefix("Filme final/") })
        let script = try #require(manifest.items.first { $0.path == "Filme final/roteiro.txt" })
        #expect(script.modified == "2020-09-13T12:26:40.000000000Z")
        #expect(script.size == 1024)
        #expect(script.sha256?.count == 64)
    }

    @Test func copiesASingleFile() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.files.file("home/Projetos/video.mov", kilobytes: 9000)
        let archiver = sandbox.archiver()
        let review = try archiver.review(sandbox.request("home/Projetos/video.mov"))
        #expect(!review.isFolder)
        _ = try archiver.copy(review)
        #expect(FileManager.default.contentsEqual(
            atPath: sandbox.path("home/Projetos/video.mov"), andPath: sandbox.path("hd/Arquivo/video.mov")))
        #expect(sandbox.exists("hd/Arquivo/video.mov.faxina.json"))
    }

    /// Whatever goes wrong, the original stays whole and nothing looks finished.
    private func fails(
        _ sandbox: ArchiveSandbox, saying reason: String, hooks: ArchiveCopier.Hooks,
        comparingOriginal: Bool = true, sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let before = try sandbox.tree("home")
        let archiver = sandbox.archiver(hooks: hooks)
        let review = try archiver.review(sandbox.request())
        do {
            _ = try archiver.copy(review)
            Issue.record("copiou", sourceLocation: sourceLocation)
        } catch let ArchiveError.interrupted(detail, leftover) {
            #expect(detail.contains(reason), "\(detail)", sourceLocation: sourceLocation)
            #expect(leftover == sandbox.path("hd/Arquivo/filme.copiando"), sourceLocation: sourceLocation)
        }
        #expect(!sandbox.exists("hd/Arquivo/filme"), sourceLocation: sourceLocation)
        #expect(!sandbox.exists("hd/Arquivo/filme.faxina.json"), sourceLocation: sourceLocation)
        #expect(sandbox.exists("hd/Arquivo/filme.copiando"), sourceLocation: sourceLocation)
        #expect(try sandbox.history() == [.started, .failed], sourceLocation: sourceLocation)
        if comparingOriginal { #expect(try sandbox.tree("home") == before, sourceLocation: sourceLocation) }
        // The next try does not write over what stayed.
        #expect(throws: ArchiveError.leftover(sandbox.path("hd/Arquivo/filme.copiando"), id: sandbox.mark()), sourceLocation: sourceLocation) {
            try archiver.review(sandbox.request())
        }
    }

    @Test(arguments: [(ENOSPC, "sem espaço"), (ENXIO, "desconectado"), (EIO, "deu erro")])
    func stopsWhenTheDiskFails(code: Int32, reason: String) throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        try fails(sandbox, saying: reason, hooks: .init(willWrite: { $0.hasSuffix("cena 1.mov") ? code : 0 }))
    }

    @Test func noticesOneByteChangedOnTheDisk() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        let copy = sandbox.path("hd/Arquivo/filme.copiando/filme/cenas/cena 1.mov")
        try fails(sandbox, saying: "não é igual", hooks: .init(willVerify: {
            let file = open(copy, O_WRONLY)
            pwrite(file, "z", 1, 4_500_000)
            close(file)
        }))
    }

    @Test(arguments: ["filme/vazio", "filme/atalho", "filme/pasta vazia", "filme/cenas"])
    func noticesWhatDisappearsFromTheDisk(item: String) throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        let gone = sandbox.path("hd/Arquivo/filme.copiando/" + item)
        try fails(sandbox, saying: "não é igual", hooks: .init(willVerify: { try? FileManager.default.removeItem(atPath: gone) }))
    }

    @Test func noticesALinkInPlaceOfTheCopy() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        let copy = sandbox.path("hd/Arquivo/filme.copiando/filme/cenas")
        let original = sandbox.path("home/Projetos/filme/cenas")
        try fails(sandbox, saying: "não é igual", hooks: .init(willVerify: {
            try? FileManager.default.removeItem(atPath: copy)
            symlink(original, copy)
        }))
    }

    @Test(arguments: [
        "cenas/cena 1.mov", "roteiro.txt", "vazio", "novo", "cenas/novo",
    ])
    func noticesTheOriginalChanging(item: String) throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        let path = sandbox.path("home/Projetos/filme/" + item)
        try fails(sandbox, saying: "O original mudou", hooks: .init(willVerify: {
            // Same size and date as before, where there was one.
            var info = stat()
            let isOld = stat(path, &info) == 0
            let file = open(path, O_WRONLY | O_CREAT, 0o600)
            pwrite(file, "z", 1, 0)
            if isOld, info.st_size > 0 { futimens(file, [info.st_atimespec, info.st_mtimespec]) }
            close(file)
        }), comparingOriginal: false)
    }

    @Test func noticesSomethingTakenFromTheOriginal() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        let gone = sandbox.path("home/Projetos/filme/cenas/ação.mov")
        try fails(
            sandbox, saying: "O original mudou",
            hooks: .init(willVerify: { try? FileManager.default.removeItem(atPath: gone) }), comparingOriginal: false)
    }

    /// Saved before its turn came: what goes is what is there, and the two match.
    @Test func aFileSavedBeforeItsTurnGoesAsItIs() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        let later = sandbox.path("home/Projetos/filme/roteiro.txt")
        let archiver = sandbox.archiver(hooks: .init(didCopy: {
            guard $0.hasSuffix("ação.mov") else { return }
            try? Data(repeating: 9, count: 1024).write(to: URL(fileURLWithPath: later))
        }))
        _ = try archiver.copy(try archiver.review(sandbox.request()))
        #expect(try sandbox.tree("hd/Arquivo/filme") == sandbox.tree("home/Projetos/filme"))
        #expect(try Data(contentsOf: URL(fileURLWithPath: sandbox.path("hd/Arquivo/filme/roteiro.txt"))).first == 9)
    }

    @Test func noticesAFileSavedAfterItsTurn() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        let path = sandbox.path("home/Projetos/filme/cenas/cena 1.mov")
        try fails(sandbox, saying: "O original mudou", hooks: .init(didCopy: {
            guard $0.hasSuffix("cena 1.mov") else { return }
            try? Data(repeating: 9, count: 5000 * 1024).write(to: URL(fileURLWithPath: path))
        }), comparingOriginal: false)
    }

    /// Opening a file, or giving it a tag, changes its record but not what it holds.
    @Test func aTagGivenMeanwhileIsNotAChange() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        let path = sandbox.path("home/Projetos/filme/cenas/cena 1.mov")
        let archiver = sandbox.archiver(hooks: .init(willVerify: { setxattr(path, "com.apple.lastuseddate#PS", "x", 1, 0, 0) }))
        _ = try archiver.copy(try archiver.review(sandbox.request()))
        #expect(sandbox.exists("hd/Arquivo/filme"))
    }

    @Test func neverTakesThePlaceOfSomethingThatAppeared() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        let taken = sandbox.path("hd/Arquivo/filme")
        let archiver = sandbox.archiver(hooks: .init(willPublish: {
            try? Data("meu".utf8).write(to: URL(fileURLWithPath: taken))
        }))
        let review = try archiver.review(sandbox.request())
        #expect(message { _ = try archiver.copy(review) }?.contains("Apareceu") == true)
        #expect(try Data(contentsOf: URL(fileURLWithPath: taken)) == Data("meu".utf8))
        #expect(sandbox.exists("hd/Arquivo/filme.copiando/filme/roteiro.txt"))
    }

    @Test func asksAgainWhenSomethingChangedSinceTheReview() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        let archiver = sandbox.archiver()
        let review = try archiver.review(sandbox.request())
        try sandbox.files.file("home/Projetos/filme/cenas/nova.mov", kilobytes: 1)
        #expect(message { _ = try archiver.copy(review) }?.contains("depois da conferência") == true)
        var other = sandbox.disk
        other.uuid = "2"
        let again = try archiver.review(sandbox.request())
        #expect(message { _ = try sandbox.archiver(disk: other).copy(again) }?.contains("disco não é mais") == true)
        #expect(message { _ = try sandbox.archiver(protected: ["home/Projetos"]).copy(again) }?.contains("protegida") == true)
        #expect(try sandbox.tree("hd/Arquivo").isEmpty)
        #expect(try sandbox.history().isEmpty)
        // Less room, but still enough, is not a change.
        other = sandbox.disk
        other.free -= 1_000_000
        _ = try sandbox.archiver(disk: other).copy(again)
        #expect(sandbox.exists("hd/Arquivo/filme"))
    }

    @Test func withoutHistoryNothingIsWritten() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        try sandbox.files.folder("historico")
        let archiver = sandbox.archiver(history: HistoryStore(fileURL: URL(fileURLWithPath: sandbox.path("historico"))))
        let review = try archiver.review(sandbox.request())
        #expect(message { _ = try archiver.copy(review) }?.contains("histórico") == true)
        #expect(try sandbox.tree("hd/Arquivo").isEmpty)
    }

    @Test func canBeCancelled() async throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        let archiver = sandbox.archiver(hooks: .init(didCopy: { _ in withUnsafeCurrentTask { $0?.cancel() } }))
        let review = try archiver.review(sandbox.request())
        await #expect(throws: ArchiveError.stopped(leftover: review.workFolder)) {
            try await Task.detached { _ = try archiver.copy(review) }.value
        }
        #expect(!sandbox.exists("hd/Arquivo/filme"))
        #expect(sandbox.exists("hd/Arquivo/filme.copiando"))
        #expect(try sandbox.history() == [.started, .failed])
    }

    /// The review did not see it, and the disk does not keep it.
    @Test(arguments: [true, false]) func whatAppearsAndIsLostIsCounted(isLink: Bool) throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.files.file("home/Projetos/filme/a", kilobytes: 1)
        try sandbox.files.file("home/Projetos/filme/sub/b", kilobytes: 1)
        var disk = sandbox.disk
        (disk.format, disk.keepsLinks) = ("exfat", false)
        let sub = sandbox.path("home/Projetos/filme/sub")
        let archiver = sandbox.archiver(disk: disk, hooks: .init(didCopy: {
            guard $0 == "a" else { return }
            if isLink { symlink("b", sub + "/link") } else { setxattr(sub + "/b", XATTR_RESOURCEFORK_NAME, "fork", 4, 0, 0) }
        }))
        let review = try archiver.review(sandbox.request())
        #expect(!review.isIncomplete)
        let copy = try archiver.copy(review)
        #expect(copy.isIncomplete)
    }

    /// Two folders down, with a file of the same size and date, as packages have.
    @Test func noticesAnotherFolderInPlaceOfTheOriginal() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        for (folder, text) in [("filme/pacotes/um", "versao 1"), ("outro", "versao 2")] {
            try sandbox.files.folder("home/Projetos/" + folder)
            let file = sandbox.path("home/Projetos/" + folder + "/package.json")
            try Data(text.utf8).write(to: URL(fileURLWithPath: file))
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: 499_162_500)], ofItemAtPath: file)
        }
        usleep(50_000)
        let (now, away, other) = (
            sandbox.path("home/Projetos/filme/pacotes/um"), sandbox.path("home/Projetos/velho"),
            sandbox.path("home/Projetos/outro"))
        try fails(sandbox, saying: "O original mudou", hooks: .init(willVerify: {
            rename(now, away)
            rename(other, now)
        }), comparingOriginal: false)
    }

    @Test func aWindowMovedInTheFinderIsNotAChange() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        try sandbox.files.file("home/Projetos/filme/.DS_Store", kilobytes: 6)
        let path = sandbox.path("home/Projetos/filme")
        let archiver = sandbox.archiver(hooks: .init(willVerify: {
            for file in [path + "/.DS_Store", path + "/cenas/.DS_Store"] {
                try? Data("janela".utf8).write(to: URL(fileURLWithPath: file))
            }
        }))
        _ = try archiver.copy(try archiver.review(sandbox.request()))
        #expect(sandbox.exists("hd/Arquivo/filme"))
    }

    @Test func noticesAForkThatDoesNotComeBack() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        let copy = sandbox.path("hd/Arquivo/filme.copiando/filme/roteiro.txt")
        try fails(sandbox, saying: "não é igual", hooks: .init(willVerify: {
            setxattr(copy, XATTR_RESOURCEFORK_NAME, "torc", 4, 0, 0)
        }))
    }

    /// Both get their names, or none does.
    @Test func aTakenManifestNameLeavesNothingHalfDone() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        let taken = sandbox.path("hd/Arquivo/filme.faxina.json")
        let archiver = sandbox.archiver(hooks: .init(willPublish: {
            try? Data("meu".utf8).write(to: URL(fileURLWithPath: taken))
        }))
        let review = try archiver.review(sandbox.request())
        #expect(message { _ = try archiver.copy(review) }?.contains("Apareceu") == true)
        #expect(!sandbox.exists("hd/Arquivo/filme"))
        #expect(sandbox.exists("hd/Arquivo/filme.copiando/filme/roteiro.txt"))
        #expect(try Data(contentsOf: URL(fileURLWithPath: taken)) == Data("meu".utf8))
    }

    /// The first flush is before reading back, the second after giving the names.
    @Test func saysWhereTheCopyIsWhenTheLastFlushFails() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        let calls = CallCount()
        let archiver = sandbox.archiver(hooks: .init(sync: { _ in calls.next() == 2 ? EIO : 0 }), flushing: true)
        let review = try archiver.review(sandbox.request())
        #expect { _ = try archiver.copy(review) } throws: { error in
            guard case ArchiveError.interrupted(let reason, let leftover) = error else { return false }
            return reason.contains("não confirmou") && leftover == sandbox.path("hd/Arquivo/filme")
        }
        #expect(sandbox.exists("hd/Arquivo/filme") && sandbox.exists("hd/Arquivo/filme.faxina.json"))
        #expect(try sandbox.history() == [.started, .failed])
    }

    /// Looked at three times: by the review, by the check before copying, and once the
    /// folder is open.
    @Test func noticesTheDiskBeingSwappedAtTheLastMoment() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        let (calls, disk) = (CallCount(), sandbox.disk)
        let archiver = Archiver(config: sandbox.files.config(), history: sandbox.files.history, home: sandbox.files.home) { _ in
            var disk = disk
            if calls.next() == 3 { disk.uuid = "2" }
            return disk
        }
        let review = try archiver.review(sandbox.request())
        #expect(message { _ = try archiver.copy(review) }?.contains("disco não é mais") == true)
        #expect(try sandbox.tree("hd/Arquivo").isEmpty)
    }

    @Test func keepsTheDatesOfBothSides() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        let original = sandbox.path("home/Projetos/filme/roteiro.txt")
        let opened = timespec(tv_sec: 1_500_000_000, tv_nsec: 0)
        let folder = sandbox.path("home/Projetos/filme")
        for path in [original, folder] {
            var info = stat()
            #expect(lstat(path, &info) == 0)
            #expect(utimensat(AT_FDCWD, path, [opened, info.st_mtimespec], 0) == 0)
        }
        // Created later than it was changed, as every downloaded file.
        try FileManager.default.setAttributes(
            [.creationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: original)
        let archiver = sandbox.archiver()
        _ = try archiver.copy(try archiver.review(sandbox.request()))
        var (one, other, top) = (stat(), stat(), stat())
        #expect(lstat(original, &one) == 0 && lstat(folder, &top) == 0)
        #expect(lstat(sandbox.path("hd/Arquivo/filme/roteiro.txt"), &other) == 0)
        #expect(one.st_birthtimespec.tv_sec == 1_700_000_000 && other.st_birthtimespec.tv_sec == 1_700_000_000)
        #expect(one.st_mtimespec.tv_sec == other.st_mtimespec.tv_sec)
        #expect(one.st_atimespec.tv_sec == opened.tv_sec && top.st_atimespec.tv_sec == opened.tv_sec)
    }

    @Test func aDiskWithoutLinksSaysSo() throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        var disk = sandbox.disk
        disk.keepsLinks = false
        let archiver = sandbox.archiver(disk: disk)
        let copy = try archiver.copy(try archiver.review(sandbox.request()))
        #expect(copy.review.isIncomplete)
        #expect(!sandbox.exists("hd/Arquivo/filme/atalho"))
        let manifest = try JSONDecoder().decode(
            ArchiveManifest.self, from: Data(contentsOf: URL(fileURLWithPath: copy.manifestPath)))
        #expect(manifest.items.filter { $0.isMissing == true }.map(\.path) == ["filme/atalho"])
    }
}

private final class Steps: @unchecked Sendable {
    private let lock = NSLock()
    private var steps: [ArchiveProgress] = []
    func add(_ step: ArchiveProgress) { lock.withLock { steps.append(step) } }
    var all: [ArchiveProgress] { lock.withLock { steps } }
}

/// On disks of each format, made and mounted by `scripts/testar-discos.sh`.
/// One at a time: one of them fills the disk.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["FAXINA_TEST_DISKS"] != nil))
struct ArchiveDiskTests {
    static let disks = (ProcessInfo.processInfo.environment["FAXINA_TEST_DISKS"] ?? "").split(separator: ":").map(String.init)

    /// The real answer, but for the images being real disks.
    private static func volume(_ folder: Int32) -> ArchiveVolume? {
        var volume = ArchiveVolume.read(folder)
        if volume?.isDiskImage == true { (volume!.isDiskImage, volume!.isExternal) = (false, true) }
        // They are small.
        volume?.free += 1_000_000_000
        return volume
    }

    @Test(arguments: disks) func keepsEverythingTheFormatCan(disk: String) throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        #expect(symlink("../../fora", sandbox.path("home/Projetos/filme/para fora")) == 0)
        // Names Windows does not like, and the companion files other disks leave behind.
        for name in ["a?b*c", "a:b", "ponto.", "._roteiro.txt", "._solto"] {
            try Data(name.utf8).write(to: URL(fileURLWithPath: sandbox.path("home/Projetos/filme/" + name)))
        }
        let name = "filme " + UUID().uuidString.prefix(8)
        let request = ArchiveRequest(source: sandbox.path("home/Projetos/filme"), folder: disk, name: name)

        let real = Archiver(config: sandbox.files.config(), history: sandbox.files.history, home: sandbox.files.home)
        #expect(message { _ = try real.review(request) }?.contains("imagem de disco") == true)

        let archiver = Archiver(
            config: sandbox.files.config(), history: sandbox.files.history, home: sandbox.files.home, volume: Self.volume)
        let before = try sandbox.tree("home")
        let review = try archiver.review(request)
        let copy = try archiver.copy(review)
        #expect(try sandbox.tree("home") == before)
        #expect(review.losses == (review.volume.isNative ? [] : ["roteiro.txt"]))
        #expect(copy.withoutAttributes == (review.volume.isNative ? 0 : 1))

        let left = try FileManager.default.contentsOfDirectory(atPath: disk).filter { $0.contains(name) && !$0.hasPrefix("._") }
        #expect(left.sorted() == [name, name + ".faxina.json"])
        for case let item as String in try #require(FileManager.default.enumerator(atPath: sandbox.path("home/Projetos/filme"))) {
            let original = sandbox.path("home/Projetos/filme/" + item)
            let copied = disk + "/" + name + "/" + item
            if let target = try? FileManager.default.destinationOfSymbolicLink(atPath: original) {
                #expect(try FileManager.default.destinationOfSymbolicLink(atPath: copied) == target)
                continue
            }
            #expect(FileManager.default.contentsEqual(atPath: original, andPath: copied), "\(item)")
            var (one, other) = (stat(), stat())
            #expect(stat(original, &one) == 0 && stat(copied, &other) == 0)
            // FAT32 keeps dates in steps of two seconds.
            #expect(abs(one.st_mtimespec.tv_sec - other.st_mtimespec.tv_sec) <= 2, "\(item)")
        }
        #expect(throws: ArchiveError.nameTaken(name)) { try archiver.review(request) }
    }

    /// From one external disk to another. Dates are rounded there, and an edit made right
    /// after the start may look older than it.
    @Test(arguments: disks) func removesAnOriginalFromAnotherDisk(disk: String) throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        let home = disk + "/casa " + UUID().uuidString.prefix(8)
        let source = home + "/Projetos/filme"
        for folder in [source, home + "/Projetos/fim"] {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(atPath: home) }
        for (name, text) in [("filme/a.txt", "versao 1"), ("filme/vazio", ""), ("vazio.txt", ""), ("b.txt", "versao 1")] {
            try Data(text.utf8).write(to: URL(fileURLWithPath: home + "/Projetos/" + name))
        }
        let (there, trash) = (sandbox.disk, home + "/Projetos/fim/")
        func move(_ name: String, _ hooks: ArchiveRemover.Hooks = .init()) throws -> ArchiveRemoval {
            let folder = URL(fileURLWithPath: home, isDirectory: true)
            let archiver = Archiver(
                config: sandbox.files.config(), history: sandbox.files.history, home: folder, volume: { _ in there },
                hooks: .init(sync: { _ in 0 }))
            let copy = try archiver.copy(try archiver.review(ArchiveRequest(
                source: home + "/Projetos/" + name, folder: sandbox.path("hd/Arquivo"),
                name: name + UUID().uuidString)))
            // Past the seconds in which the copy itself was made.
            sleep(3)
            return try ArchiveRemover(
                config: sandbox.files.config(), history: sandbox.files.history,
                trash: {
                    let place = URL(fileURLWithPath: trash + $0.lastPathComponent)
                    try FileManager.default.moveItem(at: $0, to: place)
                    return place
                }, home: folder, volume: { _ in there }, hooks: hooks
            ).moveOriginalToTrash(copy)
        }
        for (name, edited) in [("filme", "filme/a.txt"), ("b.txt", "b.txt")] {
            let path = home + "/Projetos/" + edited
            #expect(message {
                _ = try move(name, .init(willMove: { try? Data("versao 2".utf8).write(to: URL(fileURLWithPath: path)) }))
            }?.contains("mudou") == true)
            #expect(FileManager.default.fileExists(atPath: path))
        }
        for name in ["filme", "vazio.txt"] {
            #expect(try move(name).doubt == nil)
            #expect(!FileManager.default.fileExists(atPath: home + "/Projetos/" + name))
        }
    }

    @Test(arguments: disks) func goesOnAndVerifiesLater(disk: String) throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.project()
        let name = "retomada " + UUID().uuidString.prefix(8)
        let count = CallCount()
        func archiver(_ hooks: ArchiveCopier.Hooks) -> Archiver {
            Archiver(
                config: sandbox.files.config(), history: sandbox.files.history, home: sandbox.files.home,
                volume: Self.volume, hooks: hooks)
        }
        var request = ArchiveRequest(source: sandbox.path("home/Projetos/filme"), folder: disk, name: name)
        let broken = archiver(.init(willWrite: { $0.hasSuffix("cena 1.mov") && count.next() == 2 ? EIO : 0 }))
        let first = try broken.review(request)
        #expect(throws: ArchiveError.self) { _ = try broken.copy(first) }
        do {
            _ = try broken.review(request)
        } catch ArchiveError.leftover(_, let id) { request.resuming = id }
        #expect(request.resuming != nil)

        let review = try archiver(.init()).review(request)
        #expect(review.alreadyThere >= 4 << 20)
        let copy = try archiver(.init()).copy(review)
        #expect(FileManager.default.contentsEqual(
            atPath: sandbox.path("home/Projetos/filme/cenas"), andPath: disk + "/" + name + "/cenas"))
        // Also the hidden one that holds the mark, where there is one.
        let left = try FileManager.default.contentsOfDirectory(atPath: disk).filter { $0.contains("copiando") && $0.contains(name) }
        #expect(left.isEmpty)
        var record = ArchiveRecord(id: copy.id, review: review)
        record.finish(copy)
        let shelf = ArchiveShelf(volume: Self.volume)
        #expect(try shelf.verify(record, on: review.volume.path) == .matches)
        // Someone notes something about a file, and macOS writes it where the disk allows.
        #expect(setxattr(disk + "/" + name + "/cenas/ação.mov", "com.example.nota", "x", 1, 0, 0) == 0)
        #expect(try shelf.verify(record, on: review.volume.path) == .matches)
        #expect(ArchiveVolume.connected()[record.diskUUID ?? ""] == nil, "só os de /Volumes")
    }

    /// From a disk that tells `Docs` from `docs` to one that does not. The copy stops, and
    /// going on must not take one for the other.
    @Test(arguments: disks) func namesThatTheDiskPutsTogether(disk: String) throws {
        let source = try #require(Self.disks.first { pathconf($0, _PC_CASE_SENSITIVE) == 1 })
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        guard pathconf(disk, _PC_CASE_SENSITIVE) != 1 else { return }
        let home = source + "/casa " + UUID().uuidString.prefix(8)
        defer { try? FileManager.default.removeItem(atPath: home) }
        for (name, text) in [("Docs/x", "x"), ("docs/y", "y"), ("LEIA", "igual"), ("leia", "igual")] {
            let url = URL(fileURLWithPath: home + "/Projetos/filme/" + name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let archiver = Archiver(
            config: sandbox.files.config(), history: sandbox.files.history, home: URL(fileURLWithPath: home, isDirectory: true),
            volume: Self.volume, hooks: .init())
        let name = "juntos " + UUID().uuidString.prefix(8)
        var request = ArchiveRequest(source: home + "/Projetos/filme", folder: disk, name: name)
        for reasons in [["mesmo nome"], ["mesmo nome", "com esse nome"]] {
            let review = try archiver.review(request)
            let text = message { _ = try archiver.copy(review) }
            #expect(reasons.contains { text?.contains($0) == true }, "\(text ?? "copiou")")
            #expect(!FileManager.default.fileExists(atPath: disk + "/" + name))
            do { _ = try archiver.review(request) } catch ArchiveError.leftover(_, let id) { request.resuming = id }
            #expect(request.resuming != nil)
        }
    }

    /// More than fits, past the check.
    @Test(arguments: disks) func aFullDiskStopsTheCopy(disk: String) throws {
        let sandbox = try ArchiveSandbox()
        defer { sandbox.remove() }
        try sandbox.files.file("home/Projetos/grande.mov", kilobytes: 90_000)
        let name = "grande " + UUID().uuidString.prefix(8)
        let archiver = Archiver(
            config: sandbox.files.config(), history: sandbox.files.history, home: sandbox.files.home, volume: Self.volume)
        let review = try archiver.review(
            ArchiveRequest(source: sandbox.path("home/Projetos/grande.mov"), folder: disk, name: name))
        defer { try? FileManager.default.removeItem(atPath: review.workFolder) }
        #expect(message { _ = try archiver.copy(review) }?.contains("sem espaço") == true)
        #expect(!FileManager.default.fileExists(atPath: review.destination))
        #expect(sandbox.exists("home/Projetos/grande.mov"))
    }
}

final class CallCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int { lock.withLock { count += 1; return count } }
}
