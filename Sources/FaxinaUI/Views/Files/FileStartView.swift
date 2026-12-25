import FaxinaCore
import SwiftUI

/// The first screen of a search: what it does, where it looks, and the button.
struct FileStartView<Extra: View>: View {
    let settings: SettingsModel
    let title: String
    let subtitle: String
    let icon: String
    let tint: Color
    /// The only folder looked in, instead of the chosen ones.
    var folder: String?
    let scan: () async -> Void
    @ViewBuilder var extra: Extra

    var body: some View {
        VStack(spacing: 18) {
            ScreenHeader(title: title, subtitle: subtitle)
            Spacer(minLength: 0)
            Image(systemName: icon)
                .font(.system(size: 72, weight: .light))
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            if let folder {
                Label("Procura em \(folder)", systemImage: "folder")
                    .font(.system(size: 13, weight: .semibold))
                    .card(padding: 14)
            } else {
                ScrollView { FileRootsCard(model: settings) }
                    .frame(maxWidth: 560, maxHeight: 220)
            }
            if let message = settings.errorMessage {
                ErrorBanner(message: message) { settings.errorMessage = nil }.frame(maxWidth: 560)
            }
            Spacer(minLength: 0)
            RoundButton(title: "Verificar") {
                Task { await scan() }
            }
            .disabled(settings.settings.map { folder == nil && $0.fileRoots.isEmpty } ?? true)
            extra
        }
        .padding(24)
    }
}
