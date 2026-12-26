import AppKit
import FaxinaCore
import SwiftUI

/// What stays in the menu bar: the free space.
public struct MenuBarLabel: View {
    let state: AppState

    /// The bar reads aloud the description of the image itself, and not a label put on it.
    private static let icon: NSImage = {
        let icon = NSImage(systemSymbolName: "internaldrive", accessibilityDescription: "Faxina, espaço livre")
        icon?.isTemplate = true
        return icon ?? NSImage()
    }()

    public init(state: AppState) { self.state = state }

    public var body: some View {
        let free = state.disk.space.map { MenuBarText.free($0.free) }
        // The bar keeps only an image and a text, each read with its own words.
        HStack(spacing: 4) {
            Image(nsImage: Self.icon)
            if let free { Text(free) }
        }
    }
}

enum MenuBarText {
    /// Without decimals: the bar is narrow, and a number that keeps changing distracts.
    static func free(_ bytes: Int64) -> String {
        let (value, unit): (Int64, String) =
            switch bytes {
            case 1_000_000_000_000...: (bytes / 100_000_000_000, "TB")
            case 1_000_000_000...: (bytes / 1_000_000_000, "GB")
            default: (max(bytes, 0) / 1_000_000, "MB")
            }
        // Always down: less free space than there is does no harm.
        return unit == "TB" ? "\(value / 10),\(value % 10) TB" : "\(value) \(unit)"
    }

    @MainActor static func lastScan(_ model: SmartScanModel) -> String {
        if let message = model.errorMessage { return message }
        return model.phase == .idle ? "Nenhum resultado de verificação para mostrar." : SmartText.summary(model)
    }
}
