import AppKit
import FaxinaCore
import SwiftUI

/// The folders to scan and the protected ones, as in the first run and the settings.
struct FolderCards: View {
    let model: SettingsModel

    var body: some View {
        if let settings = model.settings {
            VStack(spacing: 14) {
                roots(settings.roots)
                protected(settings.protectedPaths)
            }
        }
    }

    private func roots(_ paths: [String]) -> some View {
        FolderCard(
            title: "Pastas para analisar",
            detail: "Onde a Faxina pode procurar.",
            icon: "folder",
            paths: paths,
            add: {
                let urls = FolderDialogs.choose(message: "Escolha onde a Faxina pode procurar.")
                if !urls.isEmpty { model.addRoots(urls) }
            },
            remove: { model.removeRoot($0) })
    }

    private func protected(_ paths: [String]) -> some View {
        FolderCard(
            title: "Pastas protegidas",
            detail: "Nunca são sugeridas nem tocadas.",
            icon: "checkmark.shield",
            paths: paths,
            add: {
                let urls = FolderDialogs.choose(message: "Escolha as pastas que a Faxina nunca deve tocar.")
                if !urls.isEmpty { model.addProtected(urls) }
            },
            remove: { path in
                if FolderDialogs.confirmUnprotect(path) { model.removeProtected(path) }
            })
    }
}

/// Where large files and duplicates are looked for. Apart from the project folders: personal
/// files are only read where the person asked for it.
struct FileRootsCard: View {
    let model: SettingsModel

    var body: some View {
        FolderCard(
            title: "Pastas de arquivos",
            detail: "Onde procurar arquivos grandes e duplicados. Podem ser a pasta pessoal ou um disco externo.",
            icon: "doc",
            paths: model.settings?.fileRoots ?? [],
            add: {
                let urls = FolderDialogs.choose(message: "Escolha onde a Faxina pode procurar arquivos grandes e duplicados.")
                if !urls.isEmpty { model.addFileRoots(urls) }
            },
            remove: { model.removeFileRoot($0) })
    }
}

/// The system dialogs of the folder cards.
@MainActor
private enum FolderDialogs {
    static func choose(message: String) -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.message = message
        panel.prompt = "Adicionar"
        return panel.runModal() == .OK ? panel.urls : []
    }

    /// An `NSAlert`, so that "Cancelar" is certainly the default button.
    static func confirmUnprotect(_ path: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Deixar de proteger esta pasta?"
        alert.informativeText =
            DisplayText.path(path) + "\n\nA Faxina poderá sugerir e remover o que está dentro dela."
        alert.addButton(withTitle: "Cancelar")
        alert.addButton(withTitle: "Deixar de proteger").hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }
}
