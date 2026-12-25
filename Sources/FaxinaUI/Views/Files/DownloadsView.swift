import FaxinaCore
import SwiftUI

struct DownloadsView: View {
    let state: AppState

    var body: some View {
        FileFlowView(
            state: state, model: state.downloads, tone: Screen.downloads.tone, searching: "Procurando em Downloads…"
        ) {
            FileStartView(
                settings: state.settings, title: "Downloads",
                subtitle: "Mostra os arquivos de mais de 1 MB que você baixou e talvez não use mais. "
                    + "Nada vem marcado e nada é apagado de vez.",
                icon: "arrow.down.circle", tint: Theme.amber, folder: DisplayText.path(state.downloads.downloadsPath),
                scan: { await state.downloads.scan() }
            ) {}
        } results: {
            FileResultsView(model: state.downloads)
        }
    }
}
