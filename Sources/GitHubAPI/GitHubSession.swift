// SPDX-License-Identifier: Apache-2.0
public import Foundation

/// A token as it's kept between launches.
public struct GitHubStoredCredential: Codable, Hashable, Sendable {
    /// The token for API requests.
    public var token: GitHubToken
    /// When the token expires, if it does.
    public var expiresAt: Date?
    /// The token that renews it, if any.
    public var refreshToken: GitHubToken?
    /// When the refresh token expires.
    public var refreshTokenExpiresAt: Date?

    /// Creates a stored credential.
    ///
    /// - Parameters:
    ///   - token: The token for API requests.
    ///   - expiresAt: When it expires; `nil` if it doesn't.
    ///   - refreshToken: The token that renews it.
    ///   - refreshTokenExpiresAt: When the refresh token expires.
    public init(
        token: GitHubToken,
        expiresAt: Date? = nil,
        refreshToken: GitHubToken? = nil,
        refreshTokenExpiresAt: Date? = nil
    ) {
        self.token = token
        self.expiresAt = expiresAt
        self.refreshToken = refreshToken
        self.refreshTokenExpiresAt = refreshTokenExpiresAt
    }

    /// Creates a stored credential from a sign-in result.
    ///
    /// - Parameters:
    ///   - accessToken: The result of sign-in or renewal.
    ///   - date: When it was received; expiry counts from here.
    public init(_ accessToken: GitHubAccessToken, receivedAt date: Date) {
        self.init(
            token: accessToken.token,
            expiresAt: accessToken.expiresIn.map { date.addingTimeInterval($0.timeInterval) },
            refreshToken: accessToken.refreshToken,
            refreshTokenExpiresAt: accessToken.refreshTokenExpiresIn.map { date.addingTimeInterval($0.timeInterval) }
        )
    }
}

/// Keeps a ``GitHubStoredCredential`` between launches.
///
/// Use `KeychainCredentialStore` on Apple platforms and
/// ``InMemoryCredentialStore`` in tests.
public protocol GitHubCredentialStore: Sendable {
    /// Returns the saved credential.
    ///
    /// - Returns: The credential, or `nil` if none is saved.
    /// - Throws: An error if the store can't be read.
    func load() async throws -> GitHubStoredCredential?

    /// Saves a credential, replacing the saved one.
    ///
    /// - Parameter credential: The credential.
    /// - Throws: An error if the store can't be written.
    func save(_ credential: GitHubStoredCredential) async throws

    /// Removes the saved credential, if any.
    ///
    /// - Throws: An error if the store can't be written.
    func delete() async throws
}

/// A ``GitHubCredentialStore`` that forgets everything when the app quits.
public actor InMemoryCredentialStore: GitHubCredentialStore {
    private var credential: GitHubStoredCredential?

    /// Creates a store.
    ///
    /// - Parameter credential: The credential it starts with.
    public init(_ credential: GitHubStoredCredential? = nil) {
        self.credential = credential
    }

    /// Returns the credential.
    ///
    /// - Returns: The credential, or `nil`.
    public func load() -> GitHubStoredCredential? {
        credential
    }

    /// Replaces the credential.
    ///
    /// - Parameter credential: The credential.
    public func save(_ credential: GitHubStoredCredential) {
        self.credential = credential
    }

    /// Removes the credential.
    public func delete() {
        credential = nil
    }
}

/// The signed-in GitHub account of an app: sign-in, sign-out and tokens
/// that renew themselves.
///
/// Pass the session to a ``GitHubClient`` as its credentials. Before each
/// request it supplies the saved token, renewing it first if it expires
/// within five minutes. Concurrent requests share one renewal.
///
/// ```swift
/// let session = GitHubSession(
///     deviceFlow: GitHubDeviceFlow(clientID: "Iv1.0123456789abcdef"),
///     store: KeychainCredentialStore(service: "io.github.thorfuchs.CodeDocs.GitHub")
/// )
/// let client = GitHubClient(credentials: session)
///
/// if try await session.credential() == nil {
///     try await session.signIn { authorization in
///         await show(authorization.userCode, authorization.verificationURL)
///     }
/// }
/// ```
public actor GitHubSession: GitHubCredentialProvider {
    /// The device flow for sign-in and renewal.
    public nonisolated let deviceFlow: GitHubDeviceFlow
    private let store: any GitHubCredentialStore
    private let now: @Sendable () -> Date
    private var cached: GitHubStoredCredential?
    private var isLoaded = false
    private var renewal: Task<GitHubStoredCredential, any Error>?

    /// How long before expiry a token is renewed.
    public static let renewalMargin: TimeInterval = 300

    /// Creates a session.
    ///
    /// - Parameters:
    ///   - deviceFlow: The device flow for sign-in and renewal.
    ///   - store: Where the credential is kept between launches.
    public init(deviceFlow: GitHubDeviceFlow, store: any GitHubCredentialStore) {
        self.init(deviceFlow: deviceFlow, store: store, now: { Date() })
    }

    /// Creates a session with a clock, for tests.
    init(deviceFlow: GitHubDeviceFlow, store: any GitHubCredentialStore, now: @escaping @Sendable () -> Date) {
        self.deviceFlow = deviceFlow
        self.store = store
        self.now = now
    }

    /// Signs in with device flow and saves the token.
    ///
    /// - Parameter showCode: Shows the user code and the verification URL;
    ///   sign-in waits while the user enters the code there.
    /// - Returns: The saved credential.
    /// - Throws: ``GitHubError/deviceFlow(_:)`` if the user declines or the
    ///   code expires, the store's error, or the transport's error.
    @discardableResult
    public func signIn(
        showCode: @Sendable (GitHubDeviceAuthorization) async -> Void
    ) async throws -> GitHubStoredCredential {
        let authorization = try await deviceFlow.start()
        await showCode(authorization)
        let accessToken = try await deviceFlow.waitForToken(authorization)
        let credential = GitHubStoredCredential(accessToken, receivedAt: now())
        try await replace(with: credential)
        return credential
    }

    /// Signs in with a token the user supplies, such as a personal access
    /// token, and saves it.
    ///
    /// - Parameter token: The token.
    /// - Throws: The store's error.
    public func signIn(with token: GitHubToken) async throws {
        try await replace(with: GitHubStoredCredential(token: token))
    }

    /// Forgets the token.
    ///
    /// - Throws: The store's error.
    public func signOut() async throws {
        renewal?.cancel()
        renewal = nil
        try await store.delete()
        cached = nil
        isLoaded = true
    }

    /// Returns the current credential, renewed if it was about to expire.
    ///
    /// - Returns: The credential, or `nil` when signed out.
    /// - Throws: ``GitHubError/unauthorized(message:)`` if the token expired
    ///   and can't be renewed, so the user must sign in again;
    ///   ``GitHubError/deviceFlow(_:)`` if GitHub refused the renewal; the
    ///   store's error; or the transport's error.
    public func credential() async throws -> GitHubStoredCredential? {
        if !isLoaded {
            cached = try await store.load()
            isLoaded = true
        }
        guard let credential = cached else { return nil }
        let date = now()
        guard let expiresAt = credential.expiresAt,
              expiresAt.timeIntervalSince(date) < Self.renewalMargin
        else { return credential }

        if let renewal {
            return try await renewal.value
        }
        guard let refreshToken = credential.refreshToken,
              credential.refreshTokenExpiresAt.map({ $0 > date }) ?? true
        else {
            if expiresAt > date { return credential }
            throw GitHubError.unauthorized(message: "The sign-in expired")
        }

        let flow = deviceFlow
        let clock = now
        let task = Task<GitHubStoredCredential, any Error> {
            let accessToken = try await flow.refresh(refreshToken)
            return GitHubStoredCredential(accessToken, receivedAt: clock())
        }
        renewal = task
        do {
            let renewed = try await task.value
            renewal = nil
            try await replace(with: renewed)
            return renewed
        } catch {
            renewal = nil
            throw error
        }
    }

    /// Returns the current token for a request.
    ///
    /// - Returns: The token, or `nil` when signed out.
    /// - Throws: The errors of ``credential()``.
    public func token() async throws -> GitHubToken? {
        try await credential()?.token
    }

    private func replace(with credential: GitHubStoredCredential) async throws {
        try await store.save(credential)
        cached = credential
        isLoaded = true
    }
}

extension Duration {
    /// The duration in seconds.
    var timeInterval: TimeInterval {
        let (seconds, attoseconds) = components
        return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
    }
}
