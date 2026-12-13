// SPDX-License-Identifier: Apache-2.0
public import Foundation

/// An error from the GitHub API.
///
/// Network failures and cancellation are thrown unchanged by the
/// ``HTTPTransport``; this type covers what GitHub answered.
public enum GitHubError: Error, Hashable, Sendable, CustomStringConvertible {
    /// The token is missing, invalid or expired (401).
    case unauthorized(message: String?)
    /// The resource doesn't exist, or the token can't see it (404).
    case notFound(message: String?)
    /// The token lacks a permission (403).
    case forbidden(message: String?)
    /// The request conflicts with the current state, such as a branch that
    /// moved (409).
    case conflict(message: String?)
    /// GitHub rejected the request's content (422).
    case validationFailed(message: String?)
    /// The primary or a secondary rate limit was exceeded.
    ///
    /// `rateLimit` tells when the primary limit resets; `retryAfter` is how
    /// long GitHub asked to wait.
    case rateLimited(rateLimit: GitHubRateLimit?, retryAfter: Duration?)
    /// Another unsuccessful status code.
    case http(statusCode: Int, message: String?)
    /// The response couldn't be read.
    case invalidResponse(String)
    /// Device sign-in failed.
    case deviceFlow(DeviceFlowFailure)

    /// Why a device sign-in failed.
    public enum DeviceFlowFailure: Hashable, Sendable {
        /// The user code expired before the user entered it.
        case expired
        /// The user declined.
        case accessDenied
        /// Device flow isn't enabled for the app.
        case disabled
        /// Another error that GitHub reported.
        case other(code: String, description: String?)
    }

    /// A readable summary.
    public var description: String {
        switch self {
        case .unauthorized(let message):
            "Unauthorized" + Self.suffix(message)
        case .notFound(let message):
            "Not found" + Self.suffix(message)
        case .forbidden(let message):
            "Forbidden" + Self.suffix(message)
        case .conflict(let message):
            "Conflict" + Self.suffix(message)
        case .validationFailed(let message):
            "Validation failed" + Self.suffix(message)
        case .rateLimited(let rateLimit, let retryAfter):
            if let retryAfter {
                "Rate limited; retry after \(retryAfter)"
            } else if let rateLimit {
                "Rate limited until \(rateLimit.resetDate)"
            } else {
                "Rate limited"
            }
        case .http(let statusCode, let message):
            "HTTP \(statusCode)" + Self.suffix(message)
        case .invalidResponse(let reason):
            "Invalid response: \(reason)"
        case .deviceFlow(let failure):
            switch failure {
            case .expired: "Device sign-in expired"
            case .accessDenied: "Device sign-in was declined"
            case .disabled: "Device sign-in is disabled for this app"
            case .other(let code, let description): "Device sign-in failed: \(code)" + Self.suffix(description)
            }
        }
    }

    private static func suffix(_ message: String?) -> String {
        guard let message, !message.isEmpty else { return "" }
        return ": \(message)"
    }
}

/// The state of a rate limit, from a response's `x-ratelimit-*` headers.
public struct GitHubRateLimit: Hashable, Sendable {
    /// Requests allowed per window.
    public var limit: Int
    /// Requests left in the window.
    public var remaining: Int
    /// Requests used in the window.
    public var used: Int?
    /// When the window resets.
    public var resetDate: Date
    /// The limit's resource, such as `core` or `search`.
    public var resource: String?

    /// Creates a rate limit state.
    ///
    /// - Parameters:
    ///   - limit: Requests allowed per window.
    ///   - remaining: Requests left in the window.
    ///   - used: Requests used in the window.
    ///   - resetDate: When the window resets.
    ///   - resource: The limit's resource.
    public init(limit: Int, remaining: Int, used: Int? = nil, resetDate: Date, resource: String? = nil) {
        self.limit = limit
        self.remaining = remaining
        self.used = used
        self.resetDate = resetDate
        self.resource = resource
    }

    /// Reads the rate limit headers of a response.
    ///
    /// - Parameter response: The response.
    /// - Returns: The state, or `nil` if the response has no complete set of
    ///   rate limit headers.
    public init?(response: HTTPResponse) {
        guard let limit = response.header("x-ratelimit-limit").flatMap({ Int($0) }),
              let remaining = response.header("x-ratelimit-remaining").flatMap({ Int($0) }),
              let reset = response.header("x-ratelimit-reset").flatMap({ TimeInterval($0) })
        else { return nil }
        self.init(
            limit: limit,
            remaining: remaining,
            used: response.header("x-ratelimit-used").flatMap { Int($0) },
            resetDate: Date(timeIntervalSince1970: reset),
            resource: response.header("x-ratelimit-resource")
        )
    }
}
