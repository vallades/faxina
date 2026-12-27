import Foundation

public enum PlanStoreError: Error, Equatable, Sendable, LocalizedError {
    case noPlans(String)
    case notFound(String)
    case invalidID(String)
    case invalidPlan(path: String, detail: String)
    case unsupportedVersion(Int)
    case saveFailed(path: String, detail: String)

    public var errorDescription: String? {
        switch self {
        case .noPlans(let directory):
            return "Nenhum plano salvo em \(directory). Rode `faxina scan` primeiro."
        case .notFound(let reference):
            return "Plano não encontrado: \(reference)"
        case .invalidID(let id):
            return "Identificador de plano inválido: \"\(id)\""
        case .invalidPlan(let path, let detail):
            return "Não foi possível ler o plano \(path): \(detail)"
        case .unsupportedVersion(let version):
            return "Plano na versão \(version), que este faxina não entende "
                + "(esperada: \(Plan.currentVersion)). Rode `faxina scan` de novo."
        case .saveFailed(let path, let detail):
            return "Não foi possível salvar o plano em \(path): \(detail)"
        }
    }
}

public struct PlanStore: Sendable {
    public let directory: URL
    /// Tells which plans are old.
    var now: @Sendable () -> Date = { Date() }

    /// Defaults to `~/.faxina/plans`.
    public init(directory: URL? = nil) {
        self.directory = directory
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".faxina/plans")
    }

    @discardableResult
    public func save(_ plan: Plan) throws -> URL {
        guard !plan.id.isEmpty, !plan.id.hasPrefix("."), !plan.id.contains("/") else {
            throw PlanStoreError.invalidID(plan.id)
        }
        let url = fileURL(for: plan.id)
        do {
            // Plans list local paths: keep the folder private to the user.
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try Self.encoder().encode(plan).write(to: url, options: .atomic)
        } catch {
            throw PlanStoreError.saveFailed(path: url.path, detail: SystemMessage.describe(error))
        }
        return url
    }

    /// Never takes the place of another plan: with the id taken, the plan gets a new one.
    public func saveNew(_ plan: Plan) throws -> Plan {
        var plan = plan
        for _ in 0..<20 {
            // Whole before it has its name, as in `save`.
            let draft = directory.appendingPathComponent(".\(UUID().uuidString)")
            defer { unlink(draft.path) }
            do {
                try FileManager.default.createDirectory(
                    at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try Self.encoder().encode(plan).write(to: draft, options: .withoutOverwriting)
            } catch {
                throw PlanStoreError.saveFailed(path: directory.path, detail: SystemMessage.describe(error))
            }
            if link(draft.path, fileURL(for: plan.id).path) == 0 { return plan }
            guard errno == EEXIST else {
                throw PlanStoreError.saveFailed(path: directory.path, detail: SystemMessage.describe(errno: errno))
            }
            plan.id = DependencyScanner.planID(at: Date())
        }
        throw PlanStoreError.saveFailed(path: directory.path, detail: SystemMessage.describe(errno: EEXIST))
    }

    /// `reference` is a plan id or a file path; `nil` loads the most recent plan.
    public func load(_ reference: String?) throws -> Plan {
        guard let reference else { return try read(newest()) }
        let path = (reference as NSString).expandingTildeInPath
        if !reference.contains("/") {
            let byID = fileURL(for: reference)
            if FileManager.default.fileExists(atPath: byID.path) { return try read(byID) }
        }
        guard FileManager.default.fileExists(atPath: path) else {
            throw PlanStoreError.notFound(reference)
        }
        return try read(URL(fileURLWithPath: path))
    }

    /// A plan saved here by a scan, for whoever may not choose a file to read: `id` is never
    /// a path, and links are not followed.
    public func load(id: String) throws -> Plan {
        guard Self.isScanID(id) else { throw PlanStoreError.invalidID(id) }
        let url = fileURL(for: id)
        let data: Data?
        do {
            data = try OwnFile(url: url, largest: 16_000_000).load()
        } catch {
            throw PlanStoreError.invalidPlan(
                path: url.path, detail: (error as? OwnFile.Problem)?.detail ?? SystemMessage.describe(error))
        }
        guard let data else { throw PlanStoreError.notFound(id) }
        let plan = try decode(data, from: url)
        guard plan.id == id else {
            throw PlanStoreError.invalidPlan(path: url.path, detail: "o arquivo é de outro plano")
        }
        return plan
    }

    /// The form of `DependencyScanner.planID`.
    static func isScanID(_ id: String) -> Bool {
        let parts = id.utf8.split(separator: UInt8(ascii: "-"), omittingEmptySubsequences: false)
        let digits = UInt8(ascii: "0")...UInt8(ascii: "9")
        return parts.map(\.count) == [8, 6, 4] && parts.prefix(2).allSatisfy { $0.allSatisfy(digits.contains) }
            && parts[2].allSatisfy { digits.contains($0) || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains($0) }
    }

    private func fileURL(for id: String) -> URL {
        directory.appendingPathComponent("\(id).json")
    }

    private struct Header: Decodable {
        var createdAt: Date
    }

    /// Newest by `createdAt`, not by file modification date.
    private func newest() throws -> URL {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let decoder = Self.decoder()
        let dated = names
            .filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }
            .compactMap { name -> (url: URL, date: Date)? in
                let url = directory.appendingPathComponent(name)
                guard let data = try? Data(contentsOf: url),
                    let header = try? decoder.decode(Header.self, from: data)
                else { return nil }
                return (url, header.createdAt)
            }
        let latest = dated.max { ($0.date, $0.url.lastPathComponent) < ($1.date, $1.url.lastPathComponent) }
        guard let latest else { throw PlanStoreError.noPlans(directory.path) }
        return latest.url
    }

    private struct Version: Decodable {
        var version: Int
    }

    private func read(_ url: URL) throws -> Plan {
        do {
            return try decode(Data(contentsOf: url), from: url)
        } catch let error as PlanStoreError {
            throw error
        } catch {
            throw PlanStoreError.invalidPlan(path: url.path, detail: SystemMessage.describe(error))
        }
    }

    private func decode(_ data: Data, from url: URL) throws -> Plan {
        do {
            let decoder = Self.decoder()
            // Checked first: another version may not even decode as `Plan`.
            let version = try decoder.decode(Version.self, from: data).version
            guard version == Plan.currentVersion else { throw PlanStoreError.unsupportedVersion(version) }
            return try decoder.decode(Plan.self, from: data)
        } catch let error as PlanStoreError {
            throw error
        } catch is DecodingError {
            throw PlanStoreError.invalidPlan(path: url.path, detail: "o arquivo não é um plano válido")
        } catch {
            throw PlanStoreError.invalidPlan(path: url.path, detail: SystemMessage.describe(error))
        }
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(PlanDate.string(from: date))
        }
        return encoder
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            guard let date = PlanDate.date(from: try container.decode(String.self)) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Data inválida")
            }
            return date
        }
        return decoder
    }
}

/// ISO 8601 in UTC with nanoseconds. The standard formatters stop at milliseconds,
/// which would break exact `FileIdentity.changeTime` comparisons after a round trip.
enum PlanDate {
    static func string(from date: Date) -> String {
        let interval = date.timeIntervalSinceReferenceDate
        var seconds = interval.rounded(.down)
        var nanoseconds = Int(((interval - seconds) * 1e9).rounded())
        if nanoseconds == 1_000_000_000 {
            seconds += 1
            nanoseconds = 0
        }
        let whole = Date(timeIntervalSinceReferenceDate: seconds).formatted(.iso8601)
        let fraction = String(nanoseconds)
        return whole.dropLast() + "." + String(repeating: "0", count: 9 - fraction.count) + fraction + "Z"
    }

    static func date(from string: String) -> Date? {
        var whole = string
        var fraction = 0.0
        if let dot = string.firstIndex(of: ".") {
            let digits = string[string.index(after: dot)...].prefix { $0.isASCII && $0.isNumber }
            guard let value = Double("0." + digits), !digits.isEmpty else { return nil }
            fraction = value
            whole.removeSubrange(dot..<digits.endIndex)
        }
        guard let date = try? Date(whole, strategy: .iso8601) else { return nil }
        return Date(timeIntervalSinceReferenceDate: date.timeIntervalSinceReferenceDate + fraction)
    }
}
