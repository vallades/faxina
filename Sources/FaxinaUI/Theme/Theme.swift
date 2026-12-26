import AppKit
import SwiftUI

/// Colors and shapes of the prototype.
enum Theme {
    static let lavender = Color(red: 0.77, green: 0.69, blue: 1.0)
    static let amber = Color(red: 1.0, green: 0.80, blue: 0.45)
    static let lime = Color(red: 0.80, green: 0.93, blue: 0.45)
    static let aqua = Color(red: 0.60, green: 0.94, blue: 0.96)
    static let sky = Color(red: 0.66, green: 0.86, blue: 1.0)
    static let coral = Color(red: 1.0, green: 0.55, blue: 0.47)
    static let ink = Color(red: 0.11, green: 0.07, blue: 0.25)
    static let text = Color.white
    static let secondaryText = Color.white.opacity(0.72)
    static let cardFill = Color.white.opacity(0.07)
    static let cardStroke = Color.white.opacity(0.14)
}

/// The colors behind a screen, from top to bottom.
struct Tone {
    var gradient: [Color]
    /// Upper right and lower left.
    var glows: [Color]
    /// Behind the questions asked over the screen.
    var sheet: Color

    static let purple = Tone(
        gradient: [
            Color(red: 0.23, green: 0.10, blue: 0.54), Color(red: 0.14, green: 0.06, blue: 0.33),
            Color(red: 0.08, green: 0.04, blue: 0.20),
        ],
        glows: [Color(red: 0.44, green: 0.18, blue: 0.86), Color(red: 0.55, green: 0.11, blue: 0.55)],
        sheet: Color(red: 0.17, green: 0.12, blue: 0.33))
    static let amber = Tone(
        gradient: [
            Color(red: 0.33, green: 0.18, blue: 0.05), Color(red: 0.20, green: 0.11, blue: 0.05),
            Color(red: 0.11, green: 0.07, blue: 0.04),
        ],
        glows: [Color(red: 0.66, green: 0.40, blue: 0.05), Color(red: 0.55, green: 0.15, blue: 0.13)],
        sheet: Color(red: 0.24, green: 0.14, blue: 0.10))
    static let pink = Tone(
        gradient: [
            Color(red: 0.36, green: 0.05, blue: 0.28), Color(red: 0.20, green: 0.04, blue: 0.20),
            Color(red: 0.12, green: 0.03, blue: 0.14),
        ],
        glows: [Color(red: 0.74, green: 0.10, blue: 0.48), Color(red: 0.36, green: 0.12, blue: 0.70)],
        sheet: Color(red: 0.24, green: 0.08, blue: 0.22))
}

extension Tone {
    static let rose = Tone(
        gradient: [
            Color(red: 0.38, green: 0.07, blue: 0.18), Color(red: 0.21, green: 0.05, blue: 0.15),
            Color(red: 0.12, green: 0.04, blue: 0.11),
        ],
        glows: [Color(red: 0.74, green: 0.16, blue: 0.30), Color(red: 0.40, green: 0.16, blue: 0.66)],
        sheet: Color(red: 0.25, green: 0.09, blue: 0.17))
    static let blue = Tone(
        gradient: [
            Color(red: 0.14, green: 0.18, blue: 0.48), Color(red: 0.10, green: 0.09, blue: 0.30),
            Color(red: 0.06, green: 0.05, blue: 0.18),
        ],
        glows: [Color(red: 0.16, green: 0.36, blue: 0.72), Color(red: 0.03, green: 0.42, blue: 0.40)],
        sheet: Color(red: 0.11, green: 0.13, blue: 0.32))
    static let green = Tone(
        gradient: [
            Color(red: 0.19, green: 0.26, blue: 0.05), Color(red: 0.09, green: 0.15, blue: 0.07),
            Color(red: 0.05, green: 0.08, blue: 0.05),
        ],
        glows: [Color(red: 0.36, green: 0.46, blue: 0.05), Color(red: 0.03, green: 0.38, blue: 0.30)],
        sheet: Color(red: 0.12, green: 0.19, blue: 0.10))
    static let teal = Tone(
        gradient: [
            Color(red: 0.04, green: 0.26, blue: 0.34), Color(red: 0.03, green: 0.14, blue: 0.20),
            Color(red: 0.02, green: 0.09, blue: 0.13),
        ],
        glows: [Color(red: 0.02, green: 0.42, blue: 0.46), Color(red: 0.16, green: 0.24, blue: 0.60)],
        sheet: Color(red: 0.05, green: 0.17, blue: 0.23))
    static let ember = Tone(
        gradient: [
            Color(red: 0.36, green: 0.12, blue: 0.06), Color(red: 0.21, green: 0.07, blue: 0.07),
            Color(red: 0.12, green: 0.04, blue: 0.06),
        ],
        glows: [Color(red: 0.72, green: 0.30, blue: 0.06), Color(red: 0.55, green: 0.08, blue: 0.20)],
        sheet: Color(red: 0.25, green: 0.10, blue: 0.09))
}

extension Screen {
    var tone: Tone {
        switch self {
        case .largeFiles, .downloads: .amber
        case .duplicates: .pink
        case .uninstall, .launchItems, .updates: .rose
        case .diskMap, .network, .archive: .blue
        case .junk, .battery: .green
        case .live: .teal
        case .alerts: .ember
        case .home, .smartScan, .projects, .tools, .trash, .history, .settings: .purple
        }
    }
}

struct Backdrop: View {
    var tone = Tone.purple

    var body: some View {
        ZStack {
            LinearGradient(colors: tone.gradient, startPoint: .top, endPoint: .bottom)
            RadialGradient(
                colors: [tone.glows[0].opacity(0.75), .clear],
                center: .init(x: 0.82, y: 0.02), startRadius: 0, endRadius: 460)
            RadialGradient(
                colors: [tone.glows[1].opacity(0.75), .clear],
                center: .init(x: 0.08, y: 1.0), startRadius: 0, endRadius: 440)
        }
        .ignoresSafeArea()
    }
}

extension View {
    /// The translucent panel used for every group of content.
    func card(padding: CGFloat = 20) -> some View {
        self
            .padding(padding)
            .background(Theme.cardFill, in: RoundedRectangle(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Theme.cardStroke))
    }
}

/// White capsule for the main action, translucent for the others.
struct CapsuleButtonStyle: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .foregroundStyle(prominent ? Theme.ink : Theme.text)
            .background(prominent ? Color.white : Color.white.opacity(0.14), in: Capsule())
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.4)
            .contentShape(Capsule())
    }
}

/// The round button at the foot of a screen ("Começar", "Verificar", "Limpar").
struct RoundButton: View {
    let title: String
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(Theme.text)
                .frame(width: 94, height: 94)
                .background(
                    LinearGradient(
                        colors: [
                            Color(red: 0.45, green: 0.22, blue: 0.85),
                            Color(red: 0.20, green: 0.09, blue: 0.47),
                        ],
                        startPoint: .top, endPoint: .bottom),
                    in: Circle())
                .padding(6)
                .overlay(Circle().strokeBorder(Theme.lavender.opacity(0.9), lineWidth: 3))
                .shadow(color: Theme.lavender.opacity(0.45), radius: 16)
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.4)
    }
}

/// The illustrations (see `docs/assets.md`).
struct Art: View {
    enum Name: String {
        case broom, clean, nothing, history
    }

    let name: Name
    var side: CGFloat = 160

    var body: some View {
        if let image = Self.image(name) {
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .frame(width: side, height: side)
                .accessibilityHidden(true)
        }
    }

    private static func image(_ name: Name) -> NSImage? {
        // Inside an app bundle the resources are in `Contents/Resources`, where
        // the accessor generated by older toolchains does not look.
        let packaged = Bundle.main.resourceURL?.appendingPathComponent("Faxina_FaxinaUI.bundle")
        let bundle = packaged.flatMap(Bundle.init(url:)) ?? Bundle.module
        return bundle.url(forResource: "art-" + name.rawValue, withExtension: "png")
            .flatMap(NSImage.init(contentsOf:))
    }
}

/// Title and short explanation at the top of a screen.
struct ScreenHeader: View {
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 26, weight: .bold))
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// An illustration with a sentence, for screens with nothing to list.
struct EmptyState<Actions: View>: View {
    let art: Art.Name
    let title: String
    let detail: String
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 14) {
            Art(name: art)
            Text(title).font(.system(size: 22, weight: .bold))
            Text(detail)
                .font(.system(size: 13))
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            actions
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }
}

/// An error that stays until dismissed.
struct ErrorBanner: View {
    let message: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.amber)
            Text(message)
                .font(.system(size: 13))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: dismiss) { Image(systemName: "xmark") }
                .buttonStyle(.plain)
                .accessibilityLabel("Fechar aviso")
        }
        .card(padding: 14)
    }
}
