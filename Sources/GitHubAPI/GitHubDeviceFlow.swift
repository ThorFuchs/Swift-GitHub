// SPDX-License-Identifier: Apache-2.0
public import Foundation

/// Signs a user in with OAuth device flow, without a browser in the app.
///
/// The app shows ``GitHubDeviceAuthorization/userCode`` and opens
/// ``GitHubDeviceAuthorization/verificationURL``; the user enters the code
/// there, and ``waitForToken(_:)`` returns the token.
///
/// ```swift
/// let flow = GitHubDeviceFlow(clientID: "Iv1.0123456789abcdef")
/// let authorization = try await flow.start()
/// show(authorization.userCode, authorization.verificationURL)
/// let token = try await flow.waitForToken(authorization)
/// ```
///
/// The client ID belongs to a GitHub App or OAuth app with device flow
/// enabled. A GitHub App needs no scopes: its permissions apply, limited to
/// the repositories the user installs it on.
public struct GitHubDeviceFlow: Sendable {
    /// The app's client ID.
    public let clientID: String
    /// The OAuth scopes to request; empty for a GitHub App.
    public let scopes: [String]
    /// Where to reach GitHub.
    public let configuration: GitHubConfiguration
    private let transport: any HTTPTransport
    private let sleep: @Sendable (Duration) async throws -> Void

    /// Creates a device flow.
    ///
    /// - Parameters:
    ///   - clientID: The app's client ID.
    ///   - scopes: The OAuth scopes to request, such as `repo`; empty for a
    ///     GitHub App.
    ///   - configuration: Where to reach GitHub.
    ///   - transport: Sends the requests.
    public init(
        clientID: String,
        scopes: [String] = [],
        configuration: GitHubConfiguration = .githubDotCom,
        transport: any HTTPTransport = URLSessionTransport()
    ) {
        self.init(clientID: clientID, scopes: scopes, configuration: configuration, transport: transport) {
            try await Task.sleep(for: $0)
        }
    }

    /// Creates a device flow that waits with the given function, for tests.
    init(
        clientID: String,
        scopes: [String],
        configuration: GitHubConfiguration,
        transport: any HTTPTransport,
        sleep: @escaping @Sendable (Duration) async throws -> Void
    ) {
        self.clientID = clientID
        self.scopes = scopes
        self.configuration = configuration
        self.transport = transport
        self.sleep = sleep
    }

    /// Requests a user code.
    ///
    /// - Returns: The code to show and where the user enters it.
    /// - Throws: ``GitHubError``, or the transport's error.
    public func start() async throws -> GitHubDeviceAuthorization {
        var fields = [("client_id", clientID)]
        if !scopes.isEmpty {
            fields.append(("scope", scopes.joined(separator: " ")))
        }
        let response = try await post("login/device/code", fields: fields)
        if let failure = try? GitHubJSON.decode(FailureBody.self, from: response.body) {
            throw GitHubError.deviceFlow(failure.failure)
        }
        let body = try GitHubJSON.decode(CodeBody.self, from: response.body)
        guard let url = URL(string: body.verification_uri) else {
            throw GitHubError.invalidResponse("Invalid verification URL")
        }
        return GitHubDeviceAuthorization(
            deviceCode: body.device_code,
            userCode: body.user_code,
            verificationURL: url,
            expiresIn: .seconds(body.expires_in),
            interval: .seconds(max(body.interval ?? 5, 1))
        )
    }

    /// Waits until the user has entered the code, and returns the token.
    ///
    /// It polls at the interval GitHub asks for, and slows down when told.
    ///
    /// - Parameter authorization: The result of ``start()``.
    /// - Returns: The token.
    /// - Throws: ``GitHubError/deviceFlow(_:)`` if the code expired or the
    ///   user declined, `CancellationError` if the task is cancelled, or the
    ///   transport's error.
    public func waitForToken(_ authorization: GitHubDeviceAuthorization) async throws -> GitHubAccessToken {
        var interval = authorization.interval
        var waited = Duration.zero
        while true {
            if waited >= authorization.expiresIn {
                throw GitHubError.deviceFlow(.expired)
            }
            try await sleep(interval)
            waited += interval
            let response = try await post("login/oauth/access_token", fields: [
                ("client_id", clientID),
                ("device_code", authorization.deviceCode),
                ("grant_type", "urn:ietf:params:oauth:grant-type:device_code"),
            ])
            if let failure = try? GitHubJSON.decode(FailureBody.self, from: response.body) {
                switch failure.error {
                case "authorization_pending":
                    continue
                case "slow_down":
                    interval = failure.interval.map { Duration.seconds($0) } ?? interval + .seconds(5)
                    continue
                default:
                    throw GitHubError.deviceFlow(failure.failure)
                }
            }
            return try Self.accessToken(from: response)
        }
    }

    /// Renews an expiring token with its refresh token.
    ///
    /// GitHub App tokens expire after eight hours unless the app opts out.
    /// Tokens from device flow can be renewed without a client secret.
    ///
    /// - Parameter refreshToken: The refresh token from the last sign-in or
    ///   renewal.
    /// - Returns: A new token and a new refresh token; the old ones stop
    ///   working.
    /// - Throws: ``GitHubError/deviceFlow(_:)`` if GitHub refuses, for
    ///   example because the refresh token expired, or the transport's error.
    public func refresh(_ refreshToken: GitHubToken) async throws -> GitHubAccessToken {
        let response = try await post("login/oauth/access_token", fields: [
            ("client_id", clientID),
            ("grant_type", "refresh_token"),
            ("refresh_token", refreshToken.value),
        ])
        if let failure = try? GitHubJSON.decode(FailureBody.self, from: response.body) {
            throw GitHubError.deviceFlow(failure.failure)
        }
        return try Self.accessToken(from: response)
    }

    private static func accessToken(from response: HTTPResponse) throws -> GitHubAccessToken {
        let body = try GitHubJSON.decode(TokenBody.self, from: response.body)
        return GitHubAccessToken(
            token: GitHubToken(body.access_token),
            scopes: body.scope.map { $0.split(separator: ",").map(String.init) } ?? [],
            expiresIn: body.expires_in.map { Duration.seconds($0) },
            refreshToken: body.refresh_token.map(GitHubToken.init),
            refreshTokenExpiresIn: body.refresh_token_expires_in.map { Duration.seconds($0) }
        )
    }

    // MARK: - Internals

    private func post(_ path: String, fields: [(String, String)]) async throws -> HTTPResponse {
        let url = configuration.webBaseURL.appendingPathComponent(path)
        let response = try await transport.send(HTTPRequest(
            method: .post,
            url: url,
            headers: [
                "Accept": "application/json",
                "Content-Type": "application/x-www-form-urlencoded",
                "User-Agent": configuration.userAgent,
            ],
            body: PercentEncoding.form(fields)
        ))
        guard response.isSuccess else {
            throw GitHubClient.error(for: response)
        }
        return response
    }

    // The bodies use GitHub's field names.
    private struct CodeBody: Decodable {
        var device_code: String
        var user_code: String
        var verification_uri: String
        var expires_in: Int
        var interval: Int?
    }

    private struct TokenBody: Decodable {
        var access_token: String
        var scope: String?
        var expires_in: Int?
        var refresh_token: String?
        var refresh_token_expires_in: Int?
    }

    private struct FailureBody: Decodable {
        var error: String
        var error_description: String?
        var interval: Int?

        var failure: GitHubError.DeviceFlowFailure {
            switch error {
            case "expired_token": .expired
            case "access_denied": .accessDenied
            case "device_flow_disabled": .disabled
            default: .other(code: error, description: error_description)
            }
        }
    }
}

/// A pending device sign-in: the code to show and where to enter it.
public struct GitHubDeviceAuthorization: Hashable, Sendable {
    /// The code that identifies this device while polling; keep it private.
    public var deviceCode: String
    /// The code the user enters, such as `WDJB-MJHT`.
    public var userCode: String
    /// Where the user enters the code.
    public var verificationURL: URL
    /// How long the codes stay valid.
    public var expiresIn: Duration
    /// How often to poll.
    public var interval: Duration

    /// Creates an authorization.
    ///
    /// - Parameters:
    ///   - deviceCode: The device code.
    ///   - userCode: The code the user enters.
    ///   - verificationURL: Where the user enters it.
    ///   - expiresIn: How long the codes stay valid.
    ///   - interval: How often to poll.
    public init(deviceCode: String, userCode: String, verificationURL: URL, expiresIn: Duration, interval: Duration) {
        self.deviceCode = deviceCode
        self.userCode = userCode
        self.verificationURL = verificationURL
        self.expiresIn = expiresIn
        self.interval = interval
    }
}

/// The token from a completed sign-in.
public struct GitHubAccessToken: Hashable, Sendable {
    /// The token for API requests.
    public var token: GitHubToken
    /// The granted OAuth scopes; empty for a GitHub App.
    public var scopes: [String]
    /// How long the token is valid, if it expires.
    public var expiresIn: Duration?
    /// The token that renews an expiring token, if any.
    public var refreshToken: GitHubToken?
    /// How long the refresh token is valid.
    public var refreshTokenExpiresIn: Duration?

    /// Creates a token result.
    ///
    /// - Parameters:
    ///   - token: The token for API requests.
    ///   - scopes: The granted scopes.
    ///   - expiresIn: How long the token is valid.
    ///   - refreshToken: The refresh token.
    ///   - refreshTokenExpiresIn: How long the refresh token is valid.
    public init(
        token: GitHubToken,
        scopes: [String] = [],
        expiresIn: Duration? = nil,
        refreshToken: GitHubToken? = nil,
        refreshTokenExpiresIn: Duration? = nil
    ) {
        self.token = token
        self.scopes = scopes
        self.expiresIn = expiresIn
        self.refreshToken = refreshToken
        self.refreshTokenExpiresIn = refreshTokenExpiresIn
    }
}
