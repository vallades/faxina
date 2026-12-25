import Darwin
import Foundation

/// Where personal files are never looked for, nor moved from. The scan and the
/// move to the Trash ask the same questions, so that one cannot allow what the
/// other refuses.
struct FileExclusions: Sendable {
    /// Physical form of the home folder.
    let home: [String]
    private let protectedIDs: Set<SafetyFS.ID>
    private let protectedForms: [[String]]
    /// Last component of each form.
    private let protectedNames: Set<String>

    init(protectedPaths: [String], home: URL) {
        self.home = SafetyFS.canonical(SafetyFS.split(home.path))
        var ids = Set<SafetyFS.ID>()
        var forms: [[String]] = []
        for path in protectedPaths {
            let written = SafetyFS.split(path)
            if case .success(let info) = SafetyFS.stat(SafetyFS.join(written)) { ids.insert(info.id) }
            forms.append(SafetyFS.folded(written))
            forms.append(SafetyFS.folded(SafetyFS.canonical(written)))
        }
        protectedIDs = ids
        protectedForms = forms
        protectedNames = Set(forms.compactMap(\.last))
    }

    static let dependencyFolders: Set<String> = [
        "node_modules", "venv", "__pycache__", "Pods", "DerivedData",
    ]

    /// Folders that the Finder shows as one file. Listed here because the system
    /// only recognizes the ones whose app is installed.
    static let packageExtensions: Set<String> = [
        "app", "appex", "aplibrary", "backupbundle", "band", "bundle", "dvdmedia", "dvdproj",
        "fcpbundle", "framework",
        "imovielibrary", "kext", "key", "logicx", "lrdata", "musiclibrary", "numbers", "oo3",
        "pages", "parallels", "photolibrary",
        "photoslibrary", "playground", "plugin", "pvm", "rtfd", "scriv", "sparsebundle", "theater",
        "tvlibrary", "utm", "vmwarevm", "xcodeproj", "xcworkspace",
    ]

    /// Protected, or inside something protected.
    func isProtected(_ components: [String], id: SafetyFS.ID?) -> Bool {
        if let id, protectedIDs.contains(id) { return true }
        let folded = SafetyFS.folded(components)
        return protectedForms.contains { folded.starts(with: $0) }
    }

    /// The protected item itself, wherever it is now.
    func isProtected(id: SafetyFS.ID) -> Bool { protectedIDs.contains(id) }

    /// The same for a folder whose parent is known not to be protected, without
    /// comparing the whole path of each one.
    func isProtected(name: String, id: SafetyFS.ID, _ components: () -> [String]) -> Bool {
        if protectedIDs.contains(id) { return true }
        guard !protectedNames.isEmpty, protectedNames.contains(SafetyFS.folded([name])[0]) else { return false }
        return isProtected(components(), id: nil)
    }

    /// Also when what is protected is a folder above it, whatever the spelling.
    func isProtected(downTo components: [String]) -> Bool {
        (0...components.count).contains { count in
            let folder = Array(components.prefix(count))
            return isProtected(folder, id: try? SafetyFS.lstat(SafetyFS.join(folder)).get().id)
        }
    }

    /// Why nothing inside `components` may be listed, or `nil`. Judges this folder
    /// alone: the caller asks for each one on the way down.
    func reason(folder components: [String]) -> String? {
        let path = SafetyFS.join(components)
        var info = stat()
        guard lstat(path, &info) == 0 else { return "não foi possível ler a pasta" }
        guard info.st_mode & S_IFMT == S_IFDIR else { return "o caminho não é uma pasta" }
        let id = SafetyFS.ID(device: UInt64(truncatingIfNeeded: info.st_dev), inode: UInt64(info.st_ino))
        if isProtected(components, id: id) { return "pasta protegida" }
        // The home folder itself may hold a `.git` of dotfiles: that must not hide
        // everything in it.
        if SafetyFS.folded(components) == SafetyFS.folded(home) { return nil }

        let name = components.last ?? ""
        if info.st_flags & UInt32(SF_DATALESS) != 0 { return "só está no iCloud" }
        if name.hasPrefix(".") || info.st_flags & UInt32(UF_HIDDEN) != 0 { return "pasta oculta" }
        if SafetyFS.folded(components) == SafetyFS.folded(home + ["Library"]) { return "pasta do sistema" }
        if Self.dependencyFolders.contains(name) { return "pasta de dependências" }
        if Self.isPackage(path, name: name) { return "pacote de um app" }
        if exists(path + "/.git") || isBareRepository(path) { return "repositório Git" }
        if exists(path + "/pyvenv.cfg") || exists(path + "/conda-meta") { return "ambiente Python" }
        return nil
    }

    /// `reason(folder:)` for every folder from the home folder (or the volume) down
    /// to `components`.
    ///
    /// Network volumes are left out: the same file may show up twice there, under two
    /// names that look unrelated, and the Trash may not exist.
    func reason(downTo components: [String]) -> String? {
        // Also above the home folder, whatever the spelling the protected path uses.
        for count in 0...components.count {
            let folder = Array(components.prefix(count))
            guard case .success(let info) = SafetyFS.lstat(SafetyFS.join(folder)) else {
                return "não foi possível ler a pasta"
            }
            if isProtected(folder, id: info.id) { return "pasta protegida" }
        }
        switch Self.isLocal(SafetyFS.join(components)) {
        case true?: break
        case false?: return "disco de rede"
        case nil: return "não foi possível ler a pasta"
        }
        let base: Int
        if SafetyFS.folded(components).starts(with: SafetyFS.folded(home)) {
            base = home.count
        } else if components.first == "Volumes", components.count >= 2 {
            base = 2
        } else {
            return "fora da sua pasta pessoal e dos discos externos"
        }
        for count in base...components.count {
            if let reason = reason(folder: Array(components.prefix(count))) { return reason }
        }
        return nil
    }

    /// `nil` when the system does not say.
    static func isLocal(_ path: String) -> Bool? {
        var info = statfs()
        return statfs(path, &info) == 0 ? info.f_flags & UInt32(MNT_LOCAL) != 0 : nil
    }

    /// Something inside `components` is protected.
    func hasProtected(inside components: [String]) -> Bool {
        let folded = SafetyFS.folded(components)
        return protectedForms.contains { $0.starts(with: folded) }
    }

    /// The folder is itself the repository, with no `.git` inside.
    private func isBareRepository(_ path: String) -> Bool {
        ["HEAD", "objects", "refs"].allSatisfy { exists(path + "/" + $0) }
    }

    private func exists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    private static func isPackage(_ path: String, name: String) -> Bool {
        let kind = (name as NSString).pathExtension.lowercased()
        guard !kind.isEmpty else { return false }
        if packageExtensions.contains(kind) { return true }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        return (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true
    }
}
