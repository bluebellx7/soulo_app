import Foundation

/// Supplies the Soulo account's access token to the market client.
protocol CustomMarketAuthorizing: AnyObject, Sendable {
    func accessToken() async -> String?
    /// Called once after a 401. Returns a new token, or nil when the user must sign in again.
    func refreshAfterUnauthorized() async -> String?
}

protocol CustomMarketAPI: Sendable {
    func config() async throws -> MarketConfig
    func works(module: MarketModule?, sort: String?, query: String?, cursor: String?, limit: Int) async throws -> MarketPage
    func work(id: String) async throws -> MarketWorkDetail
    func package(workID: String, version: Int) async throws -> MarketPackage
    func checkStatuses(_ items: [MarketStatusCheckItem]) async throws -> [MarketStatusCheckResult]
    func report(workID: String, request: MarketReportRequest) async throws -> MarketReportResult
    func submit(_ submission: MarketSubmission) async throws -> MarketSubmitResult
    func mySubmissions() async throws -> [MarketMyWork]
    func withdraw(workID: String, version: Int) async throws
    func blockedAuthors() async throws -> [MarketBlockedAuthor]
    func blockAuthor(workID: String) async throws -> MarketBlockedAuthor
    func unblockAuthor(authorRef: String) async throws
}

extension CustomMarketAPI {
    func works(query: String?, cursor: String?, limit: Int) async throws -> MarketPage {
        try await works(module: .platform, sort: nil, query: query, cursor: cursor, limit: limit)
    }
}

struct CustomMarketClient: CustomMarketAPI {
    var baseURL: URL = CustomMarketConfiguration.marketBase
    var session: URLSession = .shared
    var authorizer: (any CustomMarketAuthorizing)?

    func config() async throws -> MarketConfig {
        try await send("config", as: MarketConfig.self)
    }

    func works(module: MarketModule? = nil, sort: String? = nil, query: String?, cursor: String?, limit: Int = 30) async throws -> MarketPage {
        var items = [URLQueryItem(name: "limit", value: String(limit))]
        if let module { items.append(URLQueryItem(name: "module", value: module.rawValue)) }
        if let sort, !sort.isEmpty { items.append(URLQueryItem(name: "sort", value: sort)) }
        if let query = query?.trimmingCharacters(in: .whitespacesAndNewlines), !query.isEmpty {
            items.append(URLQueryItem(name: "q", value: query))
        }
        if let cursor { items.append(URLQueryItem(name: "cursor", value: cursor)) }
        return try await send("works", query: items, optionalAuth: true, as: MarketPage.self)
    }

    func work(id: String) async throws -> MarketWorkDetail {
        try await send("works/\(id)", as: MarketWorkDetail.self)
    }

    func package(workID: String, version: Int) async throws -> MarketPackage {
        try await send("works/\(workID)/versions/\(version)/package", optionalAuth: true, as: MarketPackage.self)
    }

    func checkStatuses(_ items: [MarketStatusCheckItem]) async throws -> [MarketStatusCheckResult] {
        guard !items.isEmpty else { return [] }
        struct Body: Encodable { let items: [MarketStatusCheckItem] }
        struct Reply: Decodable { let items: [MarketStatusCheckResult] }
        return try await send("works/status", method: "POST", body: Body(items: items), as: Reply.self).items
    }

    func report(workID: String, request: MarketReportRequest) async throws -> MarketReportResult {
        try await send("works/\(workID)/reports", method: "POST", body: request, optionalAuth: true, as: MarketReportResult.self)
    }

    func submit(_ submission: MarketSubmission) async throws -> MarketSubmitResult {
        try await send("submissions", method: "POST", body: submission, authorized: true, as: MarketSubmitResult.self)
    }

    func mySubmissions() async throws -> [MarketMyWork] {
        struct Reply: Decodable { let items: [MarketMyWork] }
        return try await send("me/submissions", authorized: true, as: Reply.self).items
    }

    func withdraw(workID: String, version: Int) async throws {
        struct Reply: Decodable { let status: String }
        _ = try await send("me/submissions/\(workID)/versions/\(version)/withdraw", method: "POST", authorized: true, as: Reply.self)
    }

    func blockedAuthors() async throws -> [MarketBlockedAuthor] {
        struct Reply: Decodable { let items: [MarketBlockedAuthor] }
        return try await send("me/blocked-authors", authorized: true, as: Reply.self).items
    }

    func blockAuthor(workID: String) async throws -> MarketBlockedAuthor {
        struct Body: Encodable { let workId: String }
        return try await send("me/blocked-authors", method: "POST", body: Body(workId: workID), authorized: true, as: MarketBlockedAuthor.self)
    }

    func unblockAuthor(authorRef: String) async throws {
        struct Reply: Decodable { let unblocked: Bool }
        _ = try await send("me/blocked-authors/\(authorRef)", method: "DELETE", authorized: true, as: Reply.self)
    }

    struct BrowserLogin: Decodable, Sendable {
        let code: String
        let expiresAt: Double
    }

    func inspectBrowserLogin(ticket: String) async throws -> BrowserLogin {
        struct Body: Encodable { let ticket: String }
        return try await send("account/qr/inspect", method: "POST", body: Body(ticket: ticket),
                              authorized: true, as: BrowserLogin.self)
    }

    func approveBrowserLogin(ticket: String) async throws {
        struct Body: Encodable { let ticket: String }
        struct Reply: Decodable { let approved: Bool }
        let reply = try await send("account/qr/approve", method: "POST", body: Body(ticket: ticket),
                                   authorized: true, as: Reply.self)
        guard reply.approved else { throw CustomMarketError.invalidResponse }
    }

    func recordInstallation(workID: String, version: Int, installationID: UUID, sha256: String) async throws {
        struct Body: Encodable { let version: Int; let installationId: UUID; let packageSha256: String }
        struct Reply: Decodable { let installCount: Int }
        _ = try await send("works/\(workID)/installations", method: "POST",
                           body: Body(version: version, installationId: installationID, packageSha256: sha256),
                           as: Reply.self)
    }

    static func previewURL(for relativePath: String?, baseURL: URL = CustomMarketConfiguration.marketBase) -> URL? {
        guard let relativePath, !relativePath.isEmpty else { return nil }
        return URL(string: relativePath, relativeTo: baseURL.appendingPathComponent(""))?.absoluteURL
    }

    // MARK: - Transport

    private func send<Response: Decodable>(_ path: String, query: [URLQueryItem] = [], method: String = "GET",
                                           body: (any Encodable)? = nil, authorized: Bool = false,
                                           optionalAuth: Bool = false,
                                           as type: Response.Type) async throws -> Response {
        var token: String?
        if authorized {
            token = await authorizer?.accessToken()
            guard token != nil else { throw CustomMarketError.unauthenticated }
        } else if optionalAuth {
            token = await authorizer?.accessToken()
        }
        do {
            return try await perform(path, query: query, method: method, body: body, token: token, as: type)
        } catch CustomMarketError.unauthenticated where authorized || (optionalAuth && token != nil) {
            if let renewed = await authorizer?.refreshAfterUnauthorized() {
                return try await perform(path, query: query, method: method, body: body, token: renewed, as: type)
            }
            if authorized { throw CustomMarketError.unauthenticated }
            return try await perform(path, query: query, method: method, body: body, token: nil, as: type)
        }
    }

    private func perform<Response: Decodable>(_ path: String, query: [URLQueryItem], method: String, body: (any Encodable)?,
                                              token: String?, as type: Response.Type) async throws -> Response {
        var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        if !query.isEmpty { components?.queryItems = query }
        guard let url = components?.url else { throw CustomMarketError.invalidResponse }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("ios", forHTTPHeaderField: "X-Soulo-Client")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(AnyEncodable(body))
        }
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request) }
        catch is CancellationError { throw CancellationError() }
        catch let error as URLError where error.code == .cancelled { throw CancellationError() }
        catch { throw CustomMarketError.offline }
        guard let http = response as? HTTPURLResponse else { throw CustomMarketError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw Self.error(status: http.statusCode, data: data) }
        do { return try JSONDecoder.customMarket.decode(Response.self, from: data) }
        catch { throw CustomMarketError.invalidResponse }
    }

    static func error(status: Int, data: Data) -> CustomMarketError {
        struct Body: Decodable {
            struct Detail: Decodable { let code: String; let field: String?; let message: String? }
            let error: Detail
        }
        let detail = (try? JSONDecoder().decode(Body.self, from: data))?.error
        if status == 401 { return .unauthenticated }
        if status == 410 && detail?.code == "VERSION_REVOKED" {
            return .revoked(reason: detail?.message)
        }
        return .api(status: status, code: detail?.code ?? "HTTP_ERROR", field: detail?.field, message: detail?.message)
    }
}

private struct AnyEncodable: Encodable {
    let value: any Encodable
    init(_ value: any Encodable) { self.value = value }
    func encode(to encoder: Encoder) throws { try value.encode(to: encoder) }
}
