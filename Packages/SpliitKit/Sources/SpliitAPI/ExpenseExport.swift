import Foundation

/// Fetches a group's expenses as the CSV or JSON file the web app offers.
///
/// Not tRPC: the instance serves each file from a plain route,
/// `GET /groups/<id>/expenses/export/<format>`, and writing it down again here would only mean
/// two products that have to be kept in step. Asking the server means the columns, the split-mode
/// labels, the formula escaping and — the part that is easy to get subtly wrong — each
/// participant's share, apportioned by the same code the balances tab uses, are the web app's own
/// and cannot drift from it.
public struct ExpenseExporter: Sendable {

    public enum Format: String, Sendable, CaseIterable {
        case csv, json

        var mimeSubstring: String { rawValue }
    }

    /// Why an export didn't happen.
    public enum Failure: Error, Equatable, Sendable {
        /// The instance has no such route, or no such group on it. An instance old enough not to
        /// offer the export is indistinguishable from a group it has never heard of, and neither
        /// can be retried into working.
        case unavailable
        case network(String)
        case unexpectedResponse(status: Int)
        /// The server answered, but not with the file asked for — a proxy's error page or a login
        /// wall.
        case notAFile
    }

    /// A file ready to be written out: the bytes exactly as the server sent them, BOM included
    /// for a CSV,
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

    public func export(
        _ format: Format,
        groupID: String,
        groupName: String,
        on day: Date = Date()
    ) async throws -> File {
        var request = URLRequest(url: try routeURL(groupID: groupID, format: format))
        request.httpMethod = "GET"
        request.setValue(format == .csv ? "text/csv" : "application/json", forHTTPHeaderField: "Accept")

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
        guard contentType.contains(format.mimeSubstring) else { throw Failure.notAFile }

        return File(data: data, filename: Self.filename(format, groupName: groupName, on: day))
    }

    /// `Spliit Export - <group> - YYYY-MM-DD.csv` and `Spliit Export - YYYY-MM-DD.json`, as the
    /// web app names them — its JSON file carries no group name, and neither does this one.
    ///
    /// The server's own name is only on the response as a `Content-Disposition`, with the group's
    /// name in a percent-encoded `filename*` beside an ASCII fallback; building it from the name
    /// this app already has avoids parsing that, and keeps working behind a proxy that drops the
    /// header. Characters a file name cannot hold are replaced rather than left to fail the write.
    public static func filename(_ format: Format, groupName: String, on day: Date = Date()) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:\0").union(.controlCharacters)
        let safeName = groupName.unicodeScalars
            .map { forbidden.contains($0) ? "_" : String($0) }
            .joined()
            .trimmingCharacters(in: .whitespaces)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let date = formatter.string(from: day)
        switch format {
        case .csv: return "Spliit Export - \(safeName) - \(date).csv"
        case .json: return "Spliit Export - \(date).json"
        }
    }

    func routeURL(groupID: String, format: Format) throws -> URL {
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
        components.percentEncodedPath = path + "groups/\(encoded)/expenses/export/\(format.rawValue)"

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
        case .notAFile:
            "The server’s answer wasn’t the file it was asked for."
        }
    }
}
