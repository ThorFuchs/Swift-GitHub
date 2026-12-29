// SPDX-License-Identifier: Apache-2.0
public import Foundation

/// A client for the GitHub REST API.
///
/// ```swift
/// let client = GitHubClient(token: GitHubToken(token))
/// let user = try await client.authenticatedUser()
/// let page = try await client.repositories()
/// ```
///
/// Each request asks its ``GitHubCredentialProvider`` for the token, so a
/// signed-out or refreshed token takes effect on the next request.
public actor GitHubClient {
    /// Where and how the client reaches GitHub.
    public nonisolated let configuration: GitHubConfiguration
    private let credentials: any GitHubCredentialProvider
    private let transport: any HTTPTransport

    /// The rate limit state from the latest response that reported one.
    public private(set) var rateLimit: GitHubRateLimit?

    /// Creates a client.
    ///
    /// - Parameters:
    ///   - configuration: Where and how to reach GitHub.
    ///   - credentials: Supplies the token for each request.
    ///   - transport: Sends the requests.
    public init(
        configuration: GitHubConfiguration = .githubDotCom,
        credentials: any GitHubCredentialProvider,
        transport: any HTTPTransport = URLSessionTransport()
    ) {
        self.configuration = configuration
        self.credentials = credentials
        self.transport = transport
    }

    /// Creates a client with a fixed token.
    ///
    /// - Parameters:
    ///   - token: The token, or `nil` for anonymous requests.
    ///   - configuration: Where and how to reach GitHub.
    ///   - transport: Sends the requests.
    public init(
        token: GitHubToken?,
        configuration: GitHubConfiguration = .githubDotCom,
        transport: any HTTPTransport = URLSessionTransport()
    ) {
        self.init(configuration: configuration, credentials: StaticCredentialProvider(token), transport: transport)
    }

    // MARK: - Requests

    /// Sends a request to an API path and returns the successful response.
    ///
    /// Use it for endpoints this package doesn't cover yet.
    ///
    /// - Parameters:
    ///   - method: The request method.
    ///   - path: The path below the API root, such as `/user`. Callers
    ///     percent-encode its segments.
    ///   - query: The query items.
    ///   - body: The JSON body, if any.
    /// - Returns: The response, with a status code in the 200 range.
    /// - Throws: ``GitHubError`` for an unsuccessful status code, or the
    ///   transport's error.
    public func send(
        _ method: HTTPMethod,
        path: String,
        query: [URLQueryItem] = [],
        body: Data? = nil
    ) async throws -> HTTPResponse {
        try await send(method, url: url(path: path, query: query), body: body)
    }

    /// Sends a request and decodes the JSON response.
    func request<Response: Decodable & Sendable>(
        _ method: HTTPMethod = .get,
        path: String,
        query: [URLQueryItem] = [],
        body: Data? = nil,
        as type: Response.Type = Response.self
    ) async throws -> Response {
        let response = try await send(method, path: path, query: query, body: body)
        return try GitHubJSON.decode(Response.self, from: response.body)
    }

    /// Sends a `GET` request for the first page of a list.
    func page<Element: Decodable & Sendable>(
        path: String,
        query: [URLQueryItem] = [],
        of type: Element.Type = Element.self
    ) async throws -> GitHubPage<Element> {
        try await page(url: url(path: path, query: query))
    }

    /// Returns the page after the given one.
    ///
    /// - Parameter page: A page this client returned.
    /// - Returns: The next page, or `nil` after the last page.
    /// - Throws: ``GitHubError``, or the transport's error.
    public func nextPage<Element: Decodable & Sendable>(after page: GitHubPage<Element>) async throws -> GitHubPage<Element>? {
        guard let next = page.nextURL else { return nil }
        return try await self.page(url: next)
    }

    /// Collects the items of a page and the pages after it.
    ///
    /// - Parameters:
    ///   - first: The first page.
    ///   - limit: The most items to collect.
    /// - Returns: Up to `limit` items, in order.
    /// - Throws: ``GitHubError``, the transport's error, or
    ///   `CancellationError` if the task is cancelled between pages.
    public func allItems<Element: Decodable & Sendable>(
        from first: GitHubPage<Element>,
        limit: Int = 1_000
    ) async throws -> [Element] {
        var items = Array(first.items.prefix(limit))
        var current = first
        while items.count < limit, let next = try await nextPage(after: current) {
            try Task.checkCancellation()
            items.append(contentsOf: next.items.prefix(limit - items.count))
            current = next
        }
        return items
    }

    // MARK: - Internals

    private func page<Element: Decodable & Sendable>(url: URL) async throws -> GitHubPage<Element> {
        let response = try await send(.get, url: url, body: nil)
        let items = try GitHubJSON.decode([Element].self, from: response.body)
        return GitHubPage(items: items, nextURL: LinkHeader.nextURL(in: response.header("link")))
    }

    private func url(path: String, query: [URLQueryItem]) throws -> URL {
        guard var components = URLComponents(url: configuration.apiBaseURL, resolvingAgainstBaseURL: false) else {
            throw GitHubError.invalidResponse("Invalid API base URL")
        }
        var basePath = components.percentEncodedPath
        while basePath.hasSuffix("/") {
            basePath.removeLast()
        }
        components.percentEncodedPath = basePath + (path.hasPrefix("/") ? path : "/" + path)
        if !query.isEmpty {
            components.queryItems = query
        }
        guard let url = components.url else {
            throw GitHubError.invalidResponse("Invalid request path \(path)")
        }
        return url
    }

    private func send(_ method: HTTPMethod, url: URL, body: Data?) async throws -> HTTPResponse {
        try await dispatch(prepare(method, url: url, body: body))
    }

    /// Builds a request with the current token. Nothing is sent yet.
    func prepare(_ method: HTTPMethod, url: URL, body: Data?) async throws -> HTTPRequest {
        // Never send the token to another host, such as a `Link` header that
        // points elsewhere.
        guard url.scheme == configuration.apiBaseURL.scheme,
              url.host == configuration.apiBaseURL.host,
              url.port == configuration.apiBaseURL.port
        else {
            throw GitHubError.invalidResponse("Refusing to send a request to \(url.host ?? "an unknown host")")
        }
        var headers = [
            "Accept": "application/vnd.github+json",
            "User-Agent": configuration.userAgent,
            "X-GitHub-Api-Version": configuration.apiVersion,
        ]
        if let token = try await credentials.token() {
            headers["Authorization"] = "Bearer \(token.value)"
        }
        if body != nil {
            headers["Content-Type"] = "application/json"
        }
        return HTTPRequest(method: method, url: url, headers: headers, body: body)
    }

    /// Hands a prepared request to the transport once.
    func dispatch(_ request: HTTPRequest) async throws -> HTTPResponse {
        let response = try await transport.send(request)
        if let limit = GitHubRateLimit(response: response) {
            rateLimit = limit
        }
        guard response.isSuccess else {
            throw Self.error(for: response)
        }
        return response
    }

    /// Maps an unsuccessful response to an error.
    static func error(for response: HTTPResponse) -> GitHubError {
        struct ErrorBody: Decodable {
            var message: String?
        }
        let message = (try? GitHubJSON.decode(ErrorBody.self, from: response.body))?.message
        let rateLimit = GitHubRateLimit(response: response)
        let retryAfter = response.header("retry-after").flatMap { Int($0) }.map { Duration.seconds($0) }
        switch response.statusCode {
        case 401:
            return .unauthorized(message: message)
        case 403, 429:
            if response.statusCode == 429 || retryAfter != nil || rateLimit?.remaining == 0 {
                return .rateLimited(rateLimit: rateLimit, retryAfter: retryAfter)
            }
            return .forbidden(message: message)
        case 404:
            return .notFound(message: message)
        case 409:
            return .conflict(message: message)
        case 422:
            return .validationFailed(message: message)
        default:
            return .http(statusCode: response.statusCode, message: message)
        }
    }
}
