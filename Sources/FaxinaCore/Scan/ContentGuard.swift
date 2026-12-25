import Foundation

/// What is inside can make a folder that matches a rule anything but regenerable.
enum ContentGuard {
    enum Verdict: Equatable {
        case regenerable
        /// Rebuilding may not give the same thing back. In Portuguese.
        case trashOnly(String)
        /// Holds, or may hold, something that exists nowhere else. In Portuguese.
        case keep(String)
        /// Could not be looked at, so it stays. In Portuguese.
        case unreadable(String)
    }

    static func verdict(folder: String, rule: Rule, parent: String) -> Verdict {
        guard case .success(let listing) = FileSystem.list(folder), listing.errors == 0 else {
            return .unreadable("Não foi possível ler o conteúdo da pasta: foi mantida.")
        }
        let names = Set(listing.entries.map { $0.name.lowercased() })
        let name = rule.match.dirName.lowercased()

        if names.contains("pyvenv.cfg") {
            return .trashOnly(
                "Um ambiente virtual pode ter pacotes instalados à mão, que o lockfile não recria.")
        }
        switch name {
        case ".venv", "venv":
            return .keep("Não parece um ambiente virtual (falta pyvenv.cfg): foi mantida.")
        case "target":
            return target(folder, parent: parent, names: names)
        case ".gradle":
            let secrets = [".jks", ".keystore", ".p12"]
            if names.contains("gradle.properties") || names.contains("init.d")
                || names.contains(where: { file in secrets.contains { file.hasSuffix($0) } })
            {
                return .keep("Há configurações ou chaves que o Gradle não recria: foi mantida.")
            }
        default:
            break
        }
        return .regenerable
    }

    /// Solana programs keep their generated key pairs in `target/deploy`; a new
    /// build makes different ones.
    private static func target(_ folder: String, parent: String, names: Set<String>) -> Verdict {
        if names.contains("deploy") {
            let deploy = FileSystem.join(folder, "deploy")
            guard case .success(let listing) = FileSystem.list(deploy), listing.errors == 0 else {
                return .unreadable("Não foi possível ler target/deploy: foi mantida.")
            }
            if listing.entries.contains(where: { $0.name.lowercased().contains("keypair") }) {
                return .keep("Há chaves (keypair) em target/deploy, que o build não recria iguais: foi mantida.")
            }
        }
        if FileSystem.isFile(FileSystem.join(parent, "Anchor.toml")) {
            return .trashOnly("Projeto Anchor: o build pode não recriar tudo o que há em target.")
        }
        return .regenerable
    }
}
