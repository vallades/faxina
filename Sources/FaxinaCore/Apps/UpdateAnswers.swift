import Foundation

/// Reads what the servers and Homebrew answer. All of it is data: nothing in an answer is
/// opened, run or followed.
enum UpdateAnswers {
    /// Short, and with nothing but what versions have.
    static func isVersion(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.count <= 40 && text.contains(where: \.isNumber)
            && text.unicodeScalars.allSatisfy { $0.isASCII && ($0.properties.isAlphabetic || $0.properties.numericType != nil || " .-_+()".unicodeScalars.contains($0)) }
    }

    /// Numbers by value, words by letter. A version with a word right after the number
    /// (`2.0b1`) comes before the one without it.
    static func isNewer(_ new: String, than old: String) -> Bool {
        let new = parts(new), old = parts(old)
        for index in 0..<max(new.count, old.count) {
            let a = index < new.count ? new[index] : nil, b = index < old.count ? old[index] : nil
            switch (a, b) {
            case (.number(let a)?, .number(let b)?): if a != b { return a.count != b.count ? a.count > b.count : a > b }
            case (.word(let a)?, .word(let b)?): if a != b { return a > b }
            case (.number(let a)?, nil): if a != "0" { return true }
            case (nil, .number(let b)?): if b != "0" { return false }
            case (.word?, _): return false
            case (_, .word?): return true
            case (nil, nil): return false
            }
        }
        return false
    }

    private enum Part { case number(String), word(String) }

    private static func parts(_ text: String) -> [Part] {
        var parts: [Part] = []
        var current = ""
        // `v1.2` is `1.2`.
        let isPrefixed = ["v", "V"].contains(text.prefix(1)) && text.dropFirst().first?.isNumber == true
        let text = isPrefixed ? text.dropFirst() : text[...]
        func close() {
            guard let first = current.first else { return }
            if first.isNumber {
                // No limit to how long it is.
                let digits = current.drop { $0 == "0" }
                parts.append(.number(digits.isEmpty ? "0" : String(digits)))
            } else {
                parts.append(.word(current.lowercased()))
            }
            current = ""
        }
        for character in text where character.isASCII {
            guard character.isNumber || character.isLetter else {
                close()
                continue
            }
            if let last = current.last, last.isNumber != character.isNumber { close() }
            current.append(character)
        }
        close()
        return parts
    }

    // MARK: - App Store

    struct StoreApp: Equatable {
        var version: String
        var minimumSystem: String?
        /// The version is of the Mac app. Otherwise it may be the one for the iPhone.
        var isForMac: Bool
    }

    /// By identifier, in lowercase.
    static func store(_ data: Data) throws -> [String: StoreApp] {
        guard let answer = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let results = answer["results"] as? [[String: Any]]
        else { throw UpdateFetcher.Failure("a App Store respondeu algo que a Faxina não entende") }
        var apps: [String: StoreApp] = [:]
        for result in results {
            guard let id = result["bundleId"] as? String, let version = result["version"] as? String, isVersion(version) else { continue }
            let minimum = result["minimumOsVersion"] as? String
            // The same identifier may come twice, for the Mac and for the iPhone.
            if apps[id.lowercased()]?.isForMac == true { continue }
            apps[id.lowercased()] = StoreApp(
                version: version, minimumSystem: minimum.flatMap { isVersion($0) ? $0 : nil },
                isForMac: result["kind"] as? String == "mac-software")
        }
        return apps
    }

    // MARK: - Homebrew

    struct BrewItem: Equatable {
        var name: String
        var installed: String
        /// `nil` when it said something that is not a version.
        var latest: String?
        var isCask: Bool
        var isPinned: Bool
    }

    static func brew(_ data: Data) throws -> [BrewItem] {
        guard let answer = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let formulae = answer["formulae"] as? [[String: Any]], let casks = answer["casks"] as? [[String: Any]]
        else { throw UpdateFetcher.Failure("o Homebrew respondeu algo que a Faxina não entende") }
        return (formulae.map { ($0, false) } + casks.map { ($0, true) }).compactMap { item, isCask in
            let installed = (item["installed_versions"] as? [String])?.last ?? item["installed_versions"] as? String
            guard let name = item["name"] as? String, isBrewName(name) else { return nil }
            // A cask may add a comma and a code to its version.
            func short(_ text: String?) -> String? {
                text?.split(separator: ",").first.map(String.init).flatMap { isVersion($0) ? $0 : nil }
            }
            return BrewItem(
                name: name, installed: short(installed) ?? "", latest: short(item["current_version"] as? String), isCask: isCask,
                isPinned: item["pinned"] as? Bool ?? false)
        }
    }

    /// It becomes part of a command to copy. With `owner/repository/` before, or not.
    static func isBrewName(_ name: String) -> Bool {
        let parts = name.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        return [1, 3].contains(parts.count) && parts.allSatisfy { AppCatalog.isCask($0.lowercased()) }
    }

    // MARK: - Feed of the app

    struct FeedItem: Equatable {
        /// The one to compare.
        var build = ""
        /// The one to show.
        var version: String?
        var minimumSystem: String?
        var maximumSystem: String?
    }

    struct Feed: Equatable {
        /// The versions for everyone, for the Mac.
        var items: [FeedItem] = []
        /// There are others, that say no version Faxina understands.
        var hasUnknown = false
    }

    static func feed(_ data: Data) throws -> Feed {
        let reader = FeedReader()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        parser.delegate = reader
        guard parser.parse(), !reader.isHostile, reader.isFeed else {
            throw UpdateFetcher.Failure("a lista de versões do app não está num formato conhecido")
        }
        return Feed(items: reader.items, hasUnknown: reader.hasUnknown)
    }

    private final class FeedReader: NSObject, XMLParserDelegate {
        var items: [FeedItem] = []
        var isFeed = false
        var hasUnknown = false
        var isHostile = false
        private var item: FeedItem?
        private var isLeftOut = false
        private var text = ""
        private var depth = 0

        func parser(
            _ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
            attributes: [String: String] = [:]
        ) {
            depth += 1
            text = ""
            guard depth < 50, items.count < 5000 else { return stop(parser) }
            switch name {
            case "rss": isFeed = true
            case "item":
                item = FeedItem()
                isLeftOut = false
            case "sparkle:deltas": break
            case "enclosure":
                if let system = attributes["sparkle:os"], system.lowercased() != "macos" { isLeftOut = true }
                if item?.build == "", let build = attributes["sparkle:version"] { item?.build = build }
                if item?.version == nil { item?.version = attributes["sparkle:shortVersionString"] }
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if text.utf8.count < 200 { text += string }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            depth -= 1
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            text = ""
            switch name {
            case "sparkle:version": item?.build = value
            case "sparkle:shortVersionString": item?.version = value
            case "sparkle:minimumSystemVersion": item?.minimumSystem = value
            case "sparkle:maximumSystemVersion": item?.maximumSystem = value
            // Tests and other lines that the person has to ask for.
            case "sparkle:channel": if !value.isEmpty { isLeftOut = true }
            case "item":
                if var item, !isLeftOut {
                    if let version = item.version, !isVersion(version) { item.version = nil }
                    if isVersion(item.build) { items.append(item) } else { hasUnknown = true }
                }
                item = nil
            default: break
            }
        }

        // Nothing a list of versions needs, and a known way to fill the memory.
        func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) { stop(parser) }
        func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?) {
            stop(parser)
        }

        private func stop(_ parser: XMLParser) {
            isHostile = true
            parser.abortParsing()
        }
    }
}
