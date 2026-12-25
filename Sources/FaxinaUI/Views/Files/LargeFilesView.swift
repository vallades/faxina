import SwiftUI

struct LargeFilesView: View {
    let state: AppState

    var body: some View {
        FileFlowView(
            state: state, model: state.files, tone: Screen.largeFiles.tone, searching: "Procurando arquivos…"
        ) {
            FileStartView(
                settings: state.settings, title: "Arquivos grandes",
                subtitle: "Mostra o que ocupa mais espaço nas pastas que você escolher. "
                    + "São arquivos seus: nada vem marcado e nada é apagado de vez.",
                icon: "scalemass", tint: Theme.amber, scan: { await state.files.scan() }
            ) {}
        } results: {
            FileResultsView(model: state.files)
        }
    }
}
