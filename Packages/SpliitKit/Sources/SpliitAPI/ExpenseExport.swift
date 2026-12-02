import Foundation

/// Fetches a group's expenses as the CSV file the web app offers.
///
/// Not tRPC: the instance serves the file from a plain route,
/// `GET /groups/<id>/expenses/export/csv`, and writing it down again here would only mean two
/// products that have to be kept in step. Asking the server means the columns, the split-mode
/// labels, the formula escaping and — the part that is easy to get subtly wrong — each
/// participant's share, apportioned by the same code the balances tab uses, are the web app's own
/// and cannot drift from it.
public struct ExpenseExporter: Sendable {

    /// Why an export didn't happen.
    public enum Failure: Error, Equatable, Sendable {
        /// The instance has no such route, or no such group on it. An instance old enough not to
        /// offer the export is indistinguishable from a group it has never heard of, and neither
        /// can be retried into working.
        case unavailable
        case network(String)
        case unexpectedResponse(status: Int)
        /// The server answered, but not with a CSV file — a proxy's error page or a login wall.
        case notCSV
    }

    /// A file ready to be written out: the bytes exactly as the server sent them, BOM included,
    /// and the name the web app would have saved them under.
    public struct File: Equatable, Sendable {
        public let data: Data
        public let filename: String
    }

    public let baseURL: URL
    private let session: URLSession

    /// - Parameters:
    ///   - baseURL: the instance root, as the group stores it.
    ///   - session: defaults to one shared by every exporter.
    public init(baseURL: URL, session: URLSession? = nil) {
        self.baseURL = baseURL
        self.session = session ?? Self.sharedSession
    }

    /// The server reads the whole group — every expense, with its shares — before it answers,
    /// which for a long-lived group takes longer than a tRPC call does.
    private static let sharedSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 120
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }()

    public func export(groupID: String, groupName: String, on day: Date = Date()) async throws -> File {
        var request = URLRequest(url: try routeURL(groupID: groupID))
        request.httpMethod = "GET"
        request.setValue("text/csv", forHTTPHeaderField: "Accept")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            if error is CancellationError { throw error }
            if (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw Failure.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw Failure.network("The response wasn’t an HTTP response.")
        }

        switch http.statusCode {
        case 200..<300: break
        case 404: throw Failure.unavailable
        default: throw Failure.unexpectedResponse(status: http.statusCode)
        }

        let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        guard contentType.contains("csv") else { throw Failure.notCSV }

        return File(data: data, filename: Self.filename(groupName: groupName, on: day))
    }

    /// `Spliit Export - <group> - YYYY-MM-DD.csv`, as the web app names it.
    ///
    /// The server's own name is only on the response as a `Content-Disposition`, with the group's
    /// name in a percent-encoded `filename*` beside an ASCII fallback; building it from the name
    /// this app already has avoids parsing that, and keeps working behind a proxy that drops the
    /// header. Characters a file name cannot hold are replaced rather than left to fail the write.
    public static func filename(groupName: String, on day: Date = Date()) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:\0").union(.controlCharacters)
        let safeName = groupName.unicodeScalars
            .map { forbidden.contains($0) ? "_" : String($0) }
            .joined()
            .trimmingCharacters(in: .whitespaces)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return "Spliit Export - \(safeName) - \(formatter.string(from: day)).csv"
    }

    func routeURL(groupID: String) throws -> URL {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
              components.scheme != nil, components.host != nil
        else {
            throw TRPCClientError.invalidBaseURL(baseURL.absoluteString)
        }
        var path = components.path
        if !path.hasSuffix("/") { path += "/" }
        // A group ID is a nanoid, but it also arrives from pasted links: encode it so one with a
        // slash in it cannot name a different route.
        let encoded = groupID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? groupID
        components.percentEncodedPath = path + "groups/\(encoded)/expenses/export/csv"

        guard let url = components.url else {
            throw TRPCClientError.invalidBaseURL(baseURL.absoluteString)
        }
        return url
    }
}

/// English, like the other failures in this module: the screen that offers the export words what
/// a person is told.
extension ExpenseExporter.Failure: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .unavailable:
            "This Spliit instance can’t export this group."
        case .network(let reason):
            "Couldn’t reach the server. \(reason)"
        case .unexpectedResponse(let status):
            "The server answered with status \(status)."
        case .notCSV:
            "The server’s answer wasn’t a CSV file."
        }
    }
}
