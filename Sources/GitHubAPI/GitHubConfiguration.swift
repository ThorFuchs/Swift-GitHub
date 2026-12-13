// SPDX-License-Identifier: Apache-2.0
public import Foundation

/// Where and how a ``GitHubClient`` reaches GitHub.
public struct GitHubConfiguration: Hashable, Sendable {
    /// The REST API root, such as `https://api.github.com`.
    public var apiBaseURL: URL
    /// The web root for sign-in, such as `https://github.com`.
    public var webBaseURL: URL
    /// The `User-Agent` header, which GitHub requires.
    public var userAgent: String
    /// The `X-GitHub-Api-Version` header.
    public var apiVersion: String

    /// Creates a configuration.
    ///
    /// - Parameters:
    ///   - apiBaseURL: The REST API root. For GitHub Enterprise Server this
    ///     is `https://HOST/api/v3`.
    ///   - webBaseURL: The web root for sign-in.
    ///   - userAgent: The `User-Agent` header; name your app here.
    ///   - apiVersion: The REST API version.
    public init(
        apiBaseURL: URL,
        webBaseURL: URL,
        userAgent: String = "Swift-GitHub",
        apiVersion: String = "2022-11-28"
    ) {
        self.apiBaseURL = apiBaseURL
        self.webBaseURL = webBaseURL
        self.userAgent = userAgent
        self.apiVersion = apiVersion
    }

    /// GitHub.com.
    public static let githubDotCom = GitHubConfiguration(
        apiBaseURL: URL(string: "https://api.github.com")!,
        webBaseURL: URL(string: "https://github.com")!
    )
}

/// An access token for the GitHub API.
///
/// Its description never shows the token, so it can't leak into logs.
public struct GitHubToken: Codable, Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    /// The token text.
    public let value: String

    /// Creates a token.
    ///
    /// - Parameter value: The token text, such as a personal access token
    ///   or an OAuth token.
    public init(_ value: String) {
        self.value = value
    }

    /// `GitHubToken(redacted)`.
    public var description: String { "GitHubToken(redacted)" }

    /// `GitHubToken(redacted)`.
    public var debugDescription: String { description }

    /// Decodes a token from a string.
    ///
    /// - Parameter decoder: The decoder.
    /// - Throws: `DecodingError` if the value isn't a string.
    public init(from decoder: any Decoder) throws {
        value = try decoder.singleValueContainer().decode(String.self)
    }

    /// Encodes the token as a string.
    ///
    /// - Parameter encoder: The encoder.
    /// - Throws: The encoder's error.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}

/// Supplies the token for each request a ``GitHubClient`` sends.
///
/// Implement it to read the token from the keychain, or to refresh an
/// expiring token before it's used.
public protocol GitHubCredentialProvider: Sendable {
    /// Returns the token for the next request.
    ///
    /// - Returns: The token, or `nil` to send the request without one.
    /// - Throws: An error that the request then throws.
    func token() async throws -> GitHubToken?
}

/// A ``GitHubCredentialProvider`` with a fixed token.
public struct StaticCredentialProvider: GitHubCredentialProvider {
    /// The token, or `nil` for anonymous requests.
    public let fixedToken: GitHubToken?

    /// Creates a provider.
    ///
    /// - Parameter token: The token, or `nil` for anonymous requests.
    public init(_ token: GitHubToken?) {
        fixedToken = token
    }

    /// Returns the fixed token.
    ///
    /// - Returns: The token given at creation.
    public func token() async throws -> GitHubToken? {
        fixedToken
    }
}
