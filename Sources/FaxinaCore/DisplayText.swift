import Foundation

/// How sizes, paths and dates are written, the same in the command line and in the app.
public enum DisplayText {
    /// Decimal units, as in Finder, with a decimal comma.
    public static func size(_ bytes: Int64) -> String {
        guard bytes >= 1000 else { return "\(bytes) B" }
        var value = Double(bytes)
        var unit = 0
        let units = ["B", "kB", "MB", "GB", "TB"]
        while value >= 999.95 && unit < units.count - 1 {
            value /= 1000
            unit += 1
        }
        return String(format: "%.1f", value).replacingOccurrences(of: ".", with: ",") + " " + units[unit]
    }

    /// Memory is sold and shown in units of 1024, unlike disks: 16 GB, not 17,2 GB.
    public static func memory(_ bytes: Int64) -> String {
        var value = Double(max(bytes, 0)) / 1024
        var unit = 0
        let units = ["kB", "MB", "GB", "TB"]
        // Where the text below would round up to 1024.
        while value >= (unit < 2 ? 1023.5 : 1023.95) && unit < units.count - 1 {
            value /= 1024
            unit += 1
        }
        let number = String(format: unit < 2 ? "%.0f" : "%.1f", value)
        return (number.hasSuffix(".0") ? String(number.dropLast(2)) : number)
            .replacingOccurrences(of: ".", with: ",") + " " + units[unit]
    }

    /// `share` is 1 for 100%.
    public static func percent(_ share: Double, decimals: Int = 0) -> String {
        String(format: "%.\(decimals)f", share * 100).replacingOccurrences(of: ".", with: ",") + "%"
    }

    /// The home folder as `~`, with control characters made visible.
    public static func path(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path == home { return "~" }
        return printable(path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path)
    }

    /// File names may hold newlines, escape sequences or marks that reorder the
    /// text around them: never show them raw.
    public static func printable(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            let properties = scalar.properties
            let hidden =
                properties.isBidiControl
                || [.control, .lineSeparator, .paragraphSeparator].contains(properties.generalCategory)
            result.append(hidden ? "?" : scalar)
        }
        return String(result)
    }

    public static func day(_ date: Date) -> String {
        format(date, "dd/MM/yyyy")
    }

    public static func dateTime(_ date: Date) -> String {
        format(date, "dd/MM/yyyy HH:mm")
    }

    private static func format(_ date: Date, _ pattern: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }
}
