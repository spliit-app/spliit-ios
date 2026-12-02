import Foundation
import Testing

@testable import SpliitAPI

/// Own storage, own session: suites run in parallel and the stubs must not share state.
final class ExportStubURLProtocol: URLProtocol, @unchecked Sendable {

    nonisolated(unsafe) static var answer: (status: Int, contentType: String?, body: Data) =
        (200, "text/csv; charset=utf-8", Data())
    nonisolated(unsafe) static var requests: [URLRequest] = []

    static func session() -> URLSession {
        requests = []
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ExportStubURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        Self.requests.append(request)
        var headers: [String: String] = [:]
        if let type = Self.answer.contentType { headers["Content-Type"] = type }
        let response = HTTPURLResponse(
            url: request.url!, statusCode: Self.answer.status, httpVersion: nil, headerFields: headers
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.answer.body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite("Expense export", .serialized)
struct ExpenseExportTests {

    private let base = URL(string: "https://spliit.example/")!
    /// 2026-12-02 12:00 UTC — midday, so the day is the same in every time zone from UTC-11 to +11.
    private let day = Date(timeIntervalSince1970: 1_796_212_800)

    private func exporter() -> ExpenseExporter {
        ExpenseExporter(baseURL: base, session: ExportStubURLProtocol.session())
    }

    @Test("Asks the instance for the web app's CSV route")
    func requestsTheRoute() async throws {
        ExportStubURLProtocol.answer = (200, "text/csv; charset=utf-8", Data("a".utf8))
        _ = try await exporter().export(.csv, groupID: "abc123", groupName: "Trip", on: day)

        let request = try #require(ExportStubURLProtocol.requests.first)
        #expect(request.url?.absoluteString == "https://spliit.example/groups/abc123/expenses/export/csv")
        #expect(request.httpMethod == "GET")
    }

    @Test("Keeps the instance's path prefix, with or without a trailing slash")
    func keepsPathPrefix() throws {
        let nested = ExpenseExporter(baseURL: URL(string: "https://example.org/spliit")!)
        #expect(try nested.routeURL(groupID: "g1", format: .csv).absoluteString
            == "https://example.org/spliit/groups/g1/expenses/export/csv")
    }

    @Test("A slash in the group ID cannot name a different route")
    func encodesGroupID() throws {
        let url = try ExpenseExporter(baseURL: base).routeURL(groupID: "a/../b", format: .csv)
        #expect(url.absoluteString == "https://spliit.example/groups/a%2F..%2Fb/expenses/export/csv")
    }

    @Test("Returns the bytes untouched, byte order mark included")
    func returnsBytesVerbatim() async throws {
        let csv = "\u{FEFF}\"Date\",\"Description\"\n\"2026-12-01\",\"Dîner\"".data(using: .utf8)!
        ExportStubURLProtocol.answer = (200, "text/csv; charset=utf-8", csv)

        let file = try await exporter().export(.csv, groupID: "g", groupName: "Trip", on: day)

        #expect(file.data == csv)
        #expect(file.data.prefix(3) == Data([0xEF, 0xBB, 0xBF]))
        #expect(file.filename == "Spliit Export - Trip - 2026-12-02.csv")
    }

    @Test("404 means this instance can't export the group")
    func notFound() async {
        ExportStubURLProtocol.answer = (404, "application/json", Data(#"{"error":"Invalid group ID"}"#.utf8))
        await #expect(throws: ExpenseExporter.Failure.unavailable) {
            try await exporter().export(.csv, groupID: "g", groupName: "Trip", on: day)
        }
    }

    @Test("A server error is reported with its status")
    func serverError() async {
        ExportStubURLProtocol.answer = (502, "text/html", Data())
        await #expect(throws: ExpenseExporter.Failure.unexpectedResponse(status: 502)) {
            try await exporter().export(.csv, groupID: "g", groupName: "Trip", on: day)
        }
    }

    @Test("A 200 that isn't a CSV file is refused, not shared")
    func notCSV() async {
        ExportStubURLProtocol.answer = (200, "text/html", Data("<html>Sign in</html>".utf8))
        await #expect(throws: ExpenseExporter.Failure.notAFile) {
            try await exporter().export(.csv, groupID: "g", groupName: "Trip", on: day)
        }
    }

    @Test("The JSON export asks for the JSON route and keeps the body as sent")
    func jsonExport() async throws {
        let json = Data(#"{"id":"g","name":"Trip","expenses":[]}"#.utf8)
        ExportStubURLProtocol.answer = (200, "application/json", json)

        let file = try await exporter().export(.json, groupID: "g", groupName: "Trip", on: day)

        let request = try #require(ExportStubURLProtocol.requests.first)
        #expect(request.url?.absoluteString == "https://spliit.example/groups/g/expenses/export/json")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(file.data == json)
        #expect(file.filename == "Spliit Export - 2026-12-02.json")
    }

    @Test("A CSV answer is not accepted for a JSON export")
    func wrongType() async {
        ExportStubURLProtocol.answer = (200, "text/csv", Data("a".utf8))
        await #expect(throws: ExpenseExporter.Failure.notAFile) {
            try await exporter().export(.json, groupID: "g", groupName: "Trip", on: day)
        }
    }

    @Test("File names follow the web app, and survive characters a file can't hold")
    func filenames() {
        #expect(ExpenseExporter.filename(.csv, groupName: "Weekend à Lisbonne", on: day)
            == "Spliit Export - Weekend à Lisbonne - 2026-12-02.csv")
        #expect(ExpenseExporter.filename(.csv, groupName: "日本旅行 2026", on: day)
            == "Spliit Export - 日本旅行 2026 - 2026-12-02.csv")
        #expect(ExpenseExporter.filename(.csv, groupName: "A/B: C\\D", on: day)
            == "Spliit Export - A_B_ C_D - 2026-12-02.csv")
    }
}
