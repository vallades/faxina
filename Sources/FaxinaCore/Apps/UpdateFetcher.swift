import Foundation

/// The only part of Faxina that uses the network. It asks two kinds of address, and
/// only when the person asks for updates.
public struct UpdateFetcher: Sendable {
    public enum Place: Sendable, Equatable {
        /// Apple's public list of what is in the App Store.
        case appStore(ids: [String], country: String)
        /// The list of versions that an app has inside itself the address of.
        case feed(URL)
    }

    /// In Portuguese.
    public struct Failure: Error, LocalizedError, Equatable {
        public var errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    public var fetch: @Sendable (Place) async throws -> Data

    public init(fetch: @escaping @Sendable (Place) async throws -> Data) { self.fetch = fetch }

    public static let none = UpdateFetcher { _ in throw Failure("sem rede") }

    static let largest = 8_000_000

    public static let live = UpdateFetcher { place in
        guard let url = address(place) else { throw Failure("o endereço não é seguro") }
        let guardian = Guardian(place: place)
        let session = URLSession(configuration: configuration(), delegate: guardian, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, response) = try await session.bytes(from: url)
            guard let answer = response as? HTTPURLResponse, answer.statusCode == 200 else {
                throw Failure("o servidor não respondeu como esperado")
            }
            guard answer.expectedContentLength <= Int64(largest) else { throw tooLarge }
            return try await collect(bytes, upTo: largest)
        } catch let failure as Failure {
            throw failure
        } catch let error as URLError where error.code == .notConnectedToInternet {
            throw Failure("o Mac está sem internet")
        } catch let error as URLError where error.code == .timedOut {
            throw Failure("o servidor demorou demais")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw Failure("não foi possível falar com o servidor")
        }
    }

    private static let tooLarge = Failure("a resposta é grande demais")

    /// What it says about its size is not trusted.
    static func collect<Bytes: AsyncSequence>(_ bytes: Bytes, upTo limit: Int) async throws -> Data where Bytes.Element == UInt8 {
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw tooLarge }
            data.append(byte)
        }
        return data
    }

    /// Leaves nothing in this Mac, and says nothing about it.
    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        // Otherwise it would say the name and the version of Faxina, and the languages.
        configuration.httpAdditionalHeaders = ["User-Agent": "Macintosh", "Accept-Language": "en", "Accept": "*/*"]
        return configuration
    }

    /// `nil` when it must not be asked.
    static func address(_ place: Place) -> URL? {
        switch place {
        case .feed(let url):
            return isSafe(url) ? url : nil
        case .appStore(let ids, let country):
            guard !ids.isEmpty, ids.allSatisfy(AppCatalog.isIdentifier),
                country.utf8.count == 2, country.utf8.allSatisfy({ (0x61...0x7A).contains($0) })
            else { return nil }
            var parts = URLComponents()
            parts.scheme = "https"
            parts.host = "itunes.apple.com"
            parts.path = "/lookup"
            parts.queryItems = [
                URLQueryItem(name: "bundleId", value: ids.joined(separator: ",")), URLQueryItem(name: "country", value: country),
                URLQueryItem(name: "entity", value: "macSoftware"),
            ]
            return parts.url
        }
    }

    /// `https`, to a name of the internet: not a numeric address, nor a name that is only
    /// used inside a network. The name is not resolved, so a public one that points to the
    /// inside passes; without a certificate for it, nothing is sent.
    static func isSafe(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
            url.port == nil || url.port == 443, let host = url.host(percentEncoded: false)?.lowercased(),
            host.utf8.allSatisfy({ (0x30...0x39).contains($0) || (0x61...0x7A).contains($0) || $0 == 0x2D || $0 == 0x2E })
        else { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count > 1, !labels.contains(""), let last = labels.last, !last.allSatisfy(\.isNumber) else { return false }
        return !["local", "localhost", "localdomain", "internal", "intranet", "private", "corp", "lan", "home", "box", "arpa", "test", "invalid"]
            .contains(String(last))
    }

    /// Follows only the redirections that keep to the same rules, and answers no request
    /// for a password.
    final class Guardian: NSObject, URLSessionTaskDelegate, Sendable {
        let place: Place
        init(place: Place) { self.place = place }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? {
            guard let url = request.url, UpdateFetcher.mayFollow(url, from: place) else { return nil }
            return request
        }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge
        ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
                ? (.performDefaultHandling, nil) : (.cancelAuthenticationChallenge, nil)
        }
    }

    static func mayFollow(_ url: URL, from place: Place) -> Bool {
        guard isSafe(url) else { return false }
        guard case .appStore = place else { return true }
        return url.host()?.lowercased().hasSuffix(".apple.com") == true
    }
}
