import Darwin
import Foundation

public struct ArchiveRequest: Sendable, Equatable {
    /// File or folder of the Mac.
    public var source: String
    /// Folder of the disk that receives it.
    public var folder: String
    /// Name there.
    public var name: String
    /// The copy that did not end and goes on from where it stopped.
    public var resuming: String?

    public init(source: String, folder: String, name: String? = nil, resuming: String? = nil) {
        self.source = source
        self.folder = folder
        self.resuming = resuming
        self.name = name ?? SafetyFS.split(source).last ?? ""
    }
}

/// What was seen before copying, for the person to confirm.
public struct ArchiveReview: Sendable, Equatable {
    public var request: ArchiveRequest
    public var isFolder: Bool
    public var files: Int
    public var folders: Int
    public var links: Int
    public var size: Int64
    public var volume: ArchiveVolume
    /// Links that lead out of the item: on the disk they may lead nowhere. The first ones.
    public var outsideLinks: [String]
    public var outsideLinkCount: Int
    /// Files with a part this format does not keep. The first ones.
    public var losses: [String]
    public var lossCount: Int
    /// Bytes an earlier copy left there.
    public var alreadyThere: Int64 = 0

    var identity: FileIdentity
    /// Two disks can have the same name, and take each other's place.
    var sourceDiskUUID: String?

    /// The disk cannot hold everything, so the original has to stay.
    public var isIncomplete: Bool { lossCount > 0 || (links > 0 && !volume.keepsLinks) }

    /// Where it will be.
    public var destination: String { request.folder + "/" + request.name }
    /// Where it stays until it is checked.
    public var workFolder: String { destination + ArchiveCheck.workSuffix }
}

public enum ArchiveError: Error, Sendable, Equatable, LocalizedError {
    /// Nothing was written.
    case refused(String)
    /// The same, because of the folders protected in the settings.
    case protected(String)
    /// The same, because the name is taken there.
    case nameTaken(String)
    /// An earlier copy with this name did not end, and is still at this path. `id` when it
    /// was Faxina that left it.
    case leftover(String, id: String?)
    /// Stopped halfway. The original is as it was, and what was copied is still at `leftover`.
    case interrupted(String, leftover: String)
    /// The same, because it was asked to stop.
    case stopped(leftover: String)

    public var errorDescription: String? {
        switch self {
        case .refused(let detail), .protected(let detail): detail
        case .nameTaken(let name): "Já existe “\(DisplayText.printable(name))” nessa pasta do HD. Escolha outro nome."
        case .leftover(let path, nil):
            "Já existe “\(DisplayText.printable((path as NSString).lastPathComponent))” nessa pasta do HD, e não dá para "
                + "continuar dali. Escolha outro nome, ou apague essa pasta no Finder."
        case .leftover(let path, _):
            "Uma cópia que não terminou ainda está no HD: \(DisplayText.printable((path as NSString).lastPathComponent))."
        case .interrupted(let detail, _): detail
        case .stopped: "A cópia parou a pedido."
        }
    }
}

/// Decides what may be archived and where to. Only reads.
struct ArchiveCheck {
    static let workSuffix = ".copiando"
    private static let listed = 200

    let config: Config
    let home: URL
    let inUse: InUseGuard
    let volume: @Sendable (Int32) -> ArchiveVolume?
    /// The app that is running, which would be archiving itself.
    var ownPath = Bundle.main.bundlePath

    func review(_ request: ArchiveRequest) throws -> ArchiveReview {
        let exclusions = FileExclusions(protectedPaths: config.protectedPaths, home: home)
        let source = SafetyFS.split(request.source)
        let folder = SafetyFS.split(request.folder)
        guard request.source.hasPrefix("/"), request.folder.hasPrefix("/"),
            !(source + folder).contains(".."), !(request.source + request.folder).utf8.contains(0)
        else { throw ArchiveError.refused("Caminho inválido.") }
        let request = ArchiveRequest(source: SafetyFS.join(source), folder: SafetyFS.join(folder), name: request.name,
            resuming: request.resuming)

        if let reason = Self.refusal(name: request.name) { throw ArchiveError.refused(reason) }
        try checkSource(source, exclusions)

        let item: ArchiveSource
        do {
            item = try ArchiveSource(path: request.source)
        } catch {
            throw ArchiveError.refused(Self.describe(error, request.source))
        }
        let disk = try destination(request, folder, from: item, exclusions)
        try checkInUse(request.source)
        return try measure(item, request, disk, exclusions)
    }

    // MARK: - Source

    /// Folders that hold everything of one kind: archiving one whole is a slip.
    private static let wholeFolders: Set<String> = [
        "applications", "desktop", "documents", "downloads", "library", "movies", "music", "pictures", "public",
        "sites", "system", "users",
    ]

    /// Kept by an app, that breaks or starts over without them.
    private static let appLibraries: Set<String> = [
        "aplibrary", "musiclibrary", "photolibrary", "photoslibrary", "tvlibrary",
    ]

    func checkSource(_ source: [String], _ exclusions: FileExclusions) throws {
        if exclusions.isProtected(downTo: source) {
            throw ArchiveError.protected("Está numa pasta protegida nos Ajustes. Para arquivar, deixe de proteger a pasta.")
        }
        if exclusions.hasProtected(inside: source) {
            throw ArchiveError.protected("Há uma pasta protegida nos Ajustes aqui dentro.")
        }
        if let reason = refusal(source: source, exclusions) { throw ArchiveError.refused(reason) }
    }

    private func refusal(source: [String], _ exclusions: FileExclusions) -> String? {
        let folded = SafetyFS.folded(source)
        let home = SafetyFS.folded(exclusions.home)
        let base: Int
        if folded.starts(with: home) {
            base = home.count
        } else if source.first == "Volumes", source.count >= 2 {
            base = 2
        } else {
            return "Só dá para arquivar o que está na sua pasta pessoal ou num disco externo."
        }
        let inside = source.dropFirst(base)
        if source.first == "Volumes", folded.count > 4, folded[2] == "users" {
            // The home folder of a disk with a system of its own.
            let their = folded[4]
            if their == "library" || (folded.count == 5 && Self.wholeFolders.contains(their)) {
                return "É uma pasta do sistema ou de apps."
            }
        }
        guard let last = inside.last, !home.starts(with: folded),
            !(source.first == "Volumes" && folded.count == 4 && folded[2] == "users")
        else {
            return "Isso é uma pasta pessoal ou um disco inteiro. Escolha algo dentro."
        }
        let first = SafetyFS.folded([inside.first ?? ""])[0]
        if ["library", "system", "applications"].contains(first), inside.count > 1 { return "É uma pasta do sistema ou de apps." }
        if inside.count == 1, Self.wholeFolders.contains(first) {
            return "“\(DisplayText.printable(last))” inteira é grande demais para um engano. Escolha algo dentro dela."
        }
        for count in 1...inside.count {
            let part = Array(source.prefix(base + count))
            let name = part[part.count - 1]
            var info = stat()
            guard lstat(SafetyFS.join(part), &info) == 0 else { return "Não foi possível ler: \(Self.shown(name))." }
            guard info.st_mode & S_IFMT != S_IFLNK else { return "O caminho passa por um link simbólico." }
            if name.hasPrefix(".") || info.st_flags & UInt32(UF_HIDDEN) != 0 { return "É um item oculto, ou fica dentro de um." }
            let kind = SafetyFS.folded([(name as NSString).pathExtension])[0]
            if count < inside.count, FileExclusions.packageExtensions.contains(kind) {
                return "Fica dentro de \(Self.shown(name)), que só funciona inteiro."
            }
            if kind == "app" { return "É um app. Para tirar um app do Mac, use Desinstalar." }
            if Self.isLibrary(name) { return "É a biblioteca de um app, que deve ser movida pelo próprio app." }
        }
        guard FileExclusions.isLocal(SafetyFS.join(source)) == true else { return "Está num disco de rede." }
        let own = SafetyFS.folded(SafetyFS.canonical(SafetyFS.split(ownPath)))
        if own.starts(with: folded) { return "A Faxina que está aberta fica aqui dentro." }
        return nil
    }

    func checkInUse(_ path: String, toRemove: Bool = false) throws {
        let users: [OpenProcess]
        do {
            users = try inUse.snapshot().users(of: path, project: path)
        } catch {
            throw ArchiveError.refused("Não foi possível saber se está em uso: \(error.localizedDescription).")
        }
        // The indexer only reads, and a change made by anyone is noticed at the end.
        let harmless: Set<String> = toRemove ? [] : ["mdworker", "mdworker_shared"]
        if let user = users.first(where: { !harmless.contains($0.command) }) {
            throw ArchiveError.refused(user.refusal)
        }
    }

    // MARK: - Destination

    static func refusal(name: String) -> String? {
        if name.isEmpty || name == "." || name == ".." { return "Dê um nome para a cópia." }
        if name.hasPrefix(".") { return "O nome não pode começar com ponto: o Finder esconderia a cópia." }
        if name.utf8.contains(UInt8(ascii: "/")) || name.utf8.contains(where: { $0 < 0x20 || $0 == 0x7F }) {
            return "O nome tem um caractere que não pode ser usado."
        }
        // Room for the endings of the manifest and of the folder used while copying,
        // also where accents take more space.
        if name.decomposedStringWithCanonicalMapping.utf8.count > 255 - ArchiveManifest.suffix.utf8.count {
            return "O nome é longo demais."
        }
        return nil
    }

    private func destination(
        _ request: ArchiveRequest, _ folder: [String], from item: ArchiveSource, _ exclusions: FileExclusions
    ) throws -> ArchiveVolume {
        func refuse(_ reason: String) -> ArchiveError { .refused(reason) }
        let path = request.folder
        let opened = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard opened >= 0 else { throw refuse("Não foi possível abrir a pasta do HD: \(SystemMessage.describe(errno: errno)).") }
        defer { close(opened) }
        guard let volume = volume(opened) else { throw refuse("Não foi possível identificar o disco escolhido.") }
        guard volume.isLocal else { throw refuse("É um disco de rede. Escolha um HD ligado ao Mac.") }
        guard !volume.isDiskImage else { throw refuse("É uma imagem de disco, que é um arquivo guardado em outro disco.") }
        guard volume.isExternal else { throw refuse("É o disco do Mac. Escolha um HD externo.") }
        guard volume.device != item.identity.device else { throw refuse("O original já está nesse disco.") }
        guard ArchiveVolume.knownFormats.contains(volume.format) else {
            throw refuse(
                "O formato desse disco (\(DisplayText.printable(volume.formatName))) não é aceito. "
                    + "Use APFS, Mac OS Expandido, exFAT ou FAT32.")
        }
        guard !volume.isReadOnly, faccessat(opened, ".", W_OK, AT_EACCESS) == 0 else {
            throw refuse("O Mac não consegue gravar nessa pasta do HD.")
        }
        if exclusions.isProtected(downTo: folder) { throw ArchiveError.protected("A pasta do HD está protegida nos Ajustes.") }
        let mount = SafetyFS.split(volume.path)
        for name in folder.dropFirst(folder.starts(with: mount) ? mount.count : 0) {
            if name.hasPrefix(".") { throw refuse("A pasta do HD está oculta.") }
            let kind = SafetyFS.folded([(name as NSString).pathExtension])[0]
            if FileExclusions.packageExtensions.contains(kind) || Self.isLibrary(name) {
                throw refuse("\(Self.shown(name)) é de um app. Escolha uma pasta comum do HD.")
            }
        }
        do {
            try Self.checkFree([request.name, request.name + ArchiveManifest.suffix], in: opened, volume)
        } catch let problem as ArchiveCopier.Problem {
            throw refuse(problem.message)
        }
        let workName = request.name + Self.workSuffix
        if let id = request.resuming {
            guard Self.mark(of: workName, in: opened) == id else {
                throw refuse("A cópia que não terminou não está mais nessa pasta do HD, ou não é a mesma.")
            }
            return volume
        }
        do {
            try Self.checkFree([workName], in: opened, volume)
        } catch let problem as ArchiveCopier.Problem {
            throw refuse(problem.message)
        } catch {
            throw ArchiveError.leftover(request.folder + "/" + workName, id: Self.mark(of: workName, in: opened))
        }
        return volume
    }

    // MARK: - An earlier copy

    /// On the folder of a copy that did not end: tells Faxina's from any other.
    private static let mark = "faxina.copia"

    static func setMark(_ id: String, on folder: Int32) {
        // Without it the copy cannot be resumed, and that is all.
        _ = Array(id.utf8).withUnsafeBytes { fsetxattr(folder, mark, $0.baseAddress, $0.count, 0, 0) }
    }

    /// It ended: what is left in the folder is not of a copy to go on with.
    static func clearMark(on folder: Int32) { _ = fremovexattr(folder, mark, 0) }

    static func mark(on folder: Int32) -> String? {
        var bytes = [UInt8](repeating: 0, count: 64)
        let count = fgetxattr(folder, mark, &bytes, bytes.count, 0, 0)
        guard count > 0, let id = UUID(uuidString: String(decoding: bytes.prefix(count), as: UTF8.self)) else { return nil }
        return id.uuidString
    }

    private static func mark(of name: String, in folder: Int32) -> String? {
        let work = openat(folder, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard work >= 0 else { return nil }
        defer { close(work) }
        return mark(on: work)
    }

    /// How a name is told from another on a disk that ignores case.
    private static func key(_ path: String) -> String { SafetyFS.folded(SafetyFS.split(path)).joined(separator: "/") }

    /// Bytes of the earlier copy. Everything in it has to be of the original, or it would
    /// be delivered as if it were.
    private func measureEarlier(_ review: ArchiveReview, holding known: Set<String>) throws -> Int64 {
        let path = review.workFolder + "/" + review.request.name
        var info = stat()
        guard lstat(path, &info) == 0 else {
            if errno == ENOENT { return 0 }
            throw ArchiveError.refused("Não foi possível ler a cópia que não terminou: \(SystemMessage.describe(errno: errno)).")
        }
        var size: Int64 = 0
        do {
            try ArchiveSource(path: path).walk(visit: { entry in
                let name = (entry.relative as NSString).lastPathComponent
                // Written there by macOS on its own.
                if name == ArchiveCopier.finderFile || (!review.volume.isNative && name.hasPrefix("._")) { return }
                guard known.contains(Self.key(entry.relative)) else {
                    throw ArchiveError.refused(
                        "A cópia que não terminou tem \(Self.shown(entry.relative)), que não está mais no original. "
                            + "Comece outra cópia, com outro nome.")
                }
                if entry.kind == .file { size += entry.info.st_size }
            })
        } catch let error as RemoverError {
            throw ArchiveError.refused("Não foi possível ler a cópia que não terminou: \(error.localizedDescription)")
        }
        return size
    }

    /// Where there are `._` files, they follow the item they belong to, over whatever has
    /// their name.
    static func checkFree(_ names: [String], in folder: Int32, _ volume: ArchiveVolume) throws {
        var info = stat()
        for name in names + (volume.isNative ? [] : names.map { "._" + $0 }) {
            if fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0 { throw ArchiveError.nameTaken(name) }
            guard errno == ENOENT else { throw ArchiveCopier.disk(errno, name) }
        }
    }

    private static func isLibrary(_ name: String) -> Bool {
        let name = SafetyFS.folded([name])[0]
        return appLibraries.contains((name as NSString).pathExtension) || name == "backups.backupdb"
    }

    // MARK: - Content

    private func measure(
        _ item: ArchiveSource, _ request: ArchiveRequest, _ volume: ArchiveVolume, _ exclusions: FileExclusions
    ) throws -> ArchiveReview {
        var review = ArchiveReview(
            request: request, isFolder: item.isFolder, files: 0, folders: 0, links: 0, size: 0, volume: volume,
            outsideLinks: [], outsideLinkCount: 0, losses: [], lossCount: 0, identity: item.identity,
            sourceDiskUUID: ArchiveVolume.uuid(of: item.path))
        var needed: Int64 = 0
        var known: Set<String> = []
        let block = max(volume.blockSize, 4096)

        func inspect(_ entry: ArchiveSource.Entry) throws {
            let shown = entry.relative.isEmpty ? request.name : entry.relative
            func refuse(_ reason: String) -> ArchiveError { .refused("\(Self.shown(shown)) \(reason)") }
            let id = SafetyFS.ID(
                device: UInt64(truncatingIfNeeded: entry.info.st_dev), inode: UInt64(entry.info.st_ino))
            guard !exclusions.isProtected(id: id) else {
                throw ArchiveError.protected("\(Self.shown(shown)) é uma pasta protegida nos Ajustes.")
            }
            guard (request.name + "/" + entry.relative).utf8.count <= ArchiveSource.longestPath else {
                throw refuse("tem um caminho longo demais.")
            }
            if request.resuming != nil { known.insert(Self.key(entry.relative)) }
            // The entry and what the disk rounds up.
            needed += block
            switch entry.kind {
            case .folder:
                if Self.isLibrary((entry.relative as NSString).lastPathComponent) {
                    throw refuse("é a biblioteca de um app, que deve ser movida pelo próprio app.")
                }
                review.folders += 1
            case .link:
                review.links += 1
                guard let target = ArchiveFile.target(entry.name, in: entry.directory) else {
                    throw refuse("não pôde ser lido.")
                }
                if Self.leadsOut(String(decoding: target.dropLast().map { UInt8(bitPattern: $0) }, as: UTF8.self), from: entry.relative) {
                    review.outsideLinkCount += 1
                    if review.outsideLinks.count < Self.listed { review.outsideLinks.append(shown) }
                }
            case .file:
                review.files += 1
                review.size += entry.info.st_size
                needed += (entry.info.st_size + block - 1) / block * block
                if let largest = volume.largestFile, entry.info.st_size > largest {
                    throw refuse("tem \(DisplayText.size(entry.info.st_size)), mais do que um disco \(volume.formatName) guarda num arquivo.")
                }
                guard faccessat(entry.directory, entry.name, R_OK, AT_EACCESS | AT_SYMLINK_NOFOLLOW) == 0 else {
                    throw refuse("não pode ser lido: \(SystemMessage.describe(errno: errno)).")
                }
                if !volume.isNative, entry.info.st_size == ArchiveFile.linkFileSize, looksLikeLink(entry) {
                    throw refuse("tem o mesmo conteúdo que um disco \(volume.formatName) usa para guardar links, e viraria um.")
                }
                if !volume.isNative, hasFork(entry) {
                    review.lossCount += 1
                    if review.losses.count < Self.listed { review.losses.append(shown) }
                }
            case nil: throw refuse("não é um arquivo comum, então não dá para copiar.")
            }
        }

        do {
            try Remover.withoutDownloads { try ArchiveFile.leavingAccessDates { try item.walk(visit: inspect) } }
        } catch let error as RemoverError {
            throw ArchiveError.refused(Self.describe(error, request.source))
        }
        if request.resuming != nil {
            review.alreadyThere = try measureEarlier(review, holding: known)
            needed = max(needed - review.alreadyThere, 0)
        }
        needed += needed / 100 + 200_000_000
        guard volume.free >= needed else {
            throw ArchiveError.refused(
                "Não cabe no HD: precisa de \(DisplayText.size(needed)) com a folga, e há \(DisplayText.size(volume.free)) livres.")
        }
        return review
    }

    /// Not being able to tell counts as having it.
    private func looksLikeLink(_ entry: ArchiveSource.Entry) -> Bool {
        let file = openat(entry.directory, entry.name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { return true }
        defer { close(file) }
        return ArchiveFile.looksLikeLink(file)
    }

    /// The same.
    private func hasFork(_ entry: ArchiveSource.Entry) -> Bool {
        let file = openat(entry.directory, entry.name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { return true }
        defer { close(file) }
        return ArchiveFile.forkSize(file) != 0
    }

    /// `relative` is where the link is. One written from the root always leads to the
    /// Mac, even when what it names was archived along.
    static func leadsOut(_ target: String, from relative: String) -> Bool {
        if target.hasPrefix("/") { return true }
        var depth = SafetyFS.split(relative).count - 1
        for part in SafetyFS.split(target) {
            depth += part == ".." ? -1 : 1
            if depth < 0 { return true }
        }
        return false
    }

    static func shown(_ name: String) -> String { "“\(DisplayText.printable(name))”" }

    static func describe(_ error: any Error, _ path: String) -> String {
        switch error {
        case RemoverError.changed: "O original mudou, ou não está mais lá."
        case RemoverError.symbolicLink: "O caminho passa por um link simbólico."
        case RemoverError.mountedVolume: "Há outro disco montado aqui dentro."
        case RemoverError.failed(_, let detail, _): "Não foi possível ler o original: \(detail)."
        case is GuardError: "O original não está mais lá."
        default: "Não foi possível ler o original: \(SystemMessage.describe(error))."
        }
    }
}
