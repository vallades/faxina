import FaxinaCore
import SwiftUI

/// The first screen of a search: what it does, where it looks, and the button.
struct FileStartView<Extra: View>: View {
    let settings: SettingsModel
    let title: String
    let subtitle: String
    let icon: String
    let tint: Color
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
            ScrollView { FileRootsCard(model: settings) }
                .frame(maxWidth: 560, maxHeight: 220)
            if let message = settings.errorMessage {
                ErrorBanner(message: message) { settings.errorMessage = nil }.frame(maxWidth: 560)
            }
            Spacer(minLength: 0)
            RoundButton(title: "Verificar") {
                Task { await scan() }
            }
            .disabled(settings.settings?.fileRoots.isEmpty ?? true)
            extra
        }
        .padding(24)
    }
}
