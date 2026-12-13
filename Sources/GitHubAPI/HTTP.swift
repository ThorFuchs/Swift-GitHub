// SPDX-License-Identifier: Apache-2.0
public import Foundation
#if canImport(FoundationNetworking)
public import FoundationNetworking
#endif

/// An HTTP request method.
public struct HTTPMethod: RawRepresentable, Hashable, Sendable {
    /// The method name, such as `GET`.
    public let rawValue: String

    /// Creates a method from its name.
    ///
    /// - Parameter rawValue: The method name, such as `GET`.
    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    /// `GET`.
    public static let get = HTTPMethod(rawValue: "GET")
    /// `POST`.
    public static let post = HTTPMethod(rawValue: "POST")
    /// `PUT`.
    public static let put = HTTPMethod(rawValue: "PUT")
    /// `PATCH`.
    public static let patch = HTTPMethod(rawValue: "PATCH")
    /// `DELETE`.
    public static let delete = HTTPMethod(rawValue: "DELETE")
}

/// A request that an ``HTTPTransport`` sends.
public struct HTTPRequest: Hashable, Sendable {
    /// The request method.
    public var method: HTTPMethod
    /// The complete URL, including the query.
    public var url: URL
    /// The header fields.
    public var headers: [String: String]
    /// The body, if any.
    public var body: Data?

    /// Creates a request.
    ///
    /// - Parameters:
    ///   - method: The request method.
    ///   - url: The complete URL, including the query.
    ///   - headers: The header fields.
    ///   - body: The body, if any.
    public init(method: HTTPMethod, url: URL, headers: [String: String] = [:], body: Data? = nil) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
    }
}

/// A response that an ``HTTPTransport`` returns.
public struct HTTPResponse: Hashable, Sendable {
    /// The HTTP status code.
    public var statusCode: Int
    /// The header fields, with lowercased names.
    public private(set) var headers: [String: String]
    /// The body.
    public var body: Data

    /// Creates a response.
    ///
    /// - Parameters:
    ///   - statusCode: The HTTP status code.
    ///   - headers: The header fields; their names are stored lowercased.
    ///   - body: The body.
    public init(statusCode: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.statusCode = statusCode
        var lowercased: [String: String] = [:]
        for (name, value) in headers {
            lowercased[name.lowercased()] = value
        }
        self.headers = lowercased
        self.body = body
    }

    /// Returns a header field's value, ignoring the case of its name.
    ///
    /// - Parameter name: The header field name.
    /// - Returns: The value, or `nil` if the response has no such field.
    public func header(_ name: String) -> String? {
        headers[name.lowercased()]
    }

    /// Whether the status code is in the 200 range.
    public var isSuccess: Bool {
        (200..<300).contains(statusCode)
    }
}

/// Sends HTTP requests for a ``GitHubClient`` or ``GitHubDeviceFlow``.
///
/// ``URLSessionTransport`` is the default. Provide your own to add logging or
/// caching, or to answer requests in tests.
public protocol HTTPTransport: Sendable {
    /// Sends a request and returns the response, whatever its status code.
    ///
    /// - Parameter request: The request to send.
    /// - Returns: The response.
    /// - Throws: An error if no response arrived, such as a network failure
    ///   or cancellation.
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
}

/// An ``HTTPTransport`` that uses `URLSession`.
public struct URLSessionTransport: HTTPTransport {
    /// The session that sends the requests.
    public let session: URLSession

    /// Creates a transport.
    ///
    /// - Parameter session: The session that sends the requests.
    public init(session: URLSession = .shared) {
        self.session = session
    }

    /// Sends a request with the session.
    ///
    /// - Parameter request: The request to send.
    /// - Returns: The response.
    /// - Throws: The session's error, or `URLError(.badServerResponse)` if the
    ///   response isn't an HTTP response.
    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method.rawValue
        for (name, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }
        urlRequest.httpBody = request.body
        let (data, response) = try await session.data(for: urlRequest)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        var headers: [String: String] = [:]
        for (name, value) in http.allHeaderFields {
            if let name = name as? String, let value = value as? String {
                headers[name] = value
            }
        }
        return HTTPResponse(statusCode: http.statusCode, headers: headers, body: data)
    }
}
