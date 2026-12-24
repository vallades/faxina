import FaxinaCore
import Foundation

/// The sections of the results, by the rule that found each folder.
enum CleanupGroup: CaseIterable, Identifiable {
    case dependencies, builds, python, gradle, other

    var id: Self { self }

    init(ruleID: String) {
        self =
            switch ruleID {
            case "node-modules": .dependencies
            case "next-build", "turbo-cache", "cargo-target": .builds
            case "python-dot-venv", "python-venv": .python
            case "gradle-project": .gradle
            default: .other
            }
    }

    var title: String {
        switch self {
        case .dependencies: "Dependências"
        case .builds: "Builds"
        case .python: "Python"
        case .gradle: "Gradle"
        case .other: "Outras"
        }
    }
}

enum CleanupText {
    static func folders(_ count: Int) -> String {
        count == 1 ? "1 pasta" : "\(count) pastas"
    }

    /// Every size is an upper bound.
    static func upTo(_ bytes: Int64) -> String {
        "até " + DisplayText.size(bytes)
    }
}
