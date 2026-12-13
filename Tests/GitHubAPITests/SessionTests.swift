// SPDX-License-Identifier: Apache-2.0
import Foundation
import Synchronization
import Testing
@testable import GitHubAPI

/// A clock that tests move by hand.
final class TestClock: Sendable {
    private let date = Mutex(Date(timeIntervalSince1970: 1_800_000_000))

    var now: Date {
        date.withLock { $0 }
    }

    func advance(by seconds: TimeInterval) {
        date.withLock { $0 = $0.addingTimeInterval(seconds) }
    }
}

/// Remembers the user code a sign-in showed.
final class ShownCode: Sendable {
    private let code = Mutex<String?>(nil)

    var value: String? {
        code.withLock { $0 }
    }

    func set(_ value: String) {
        code.withLock { $0 = value }
    }
}

@Suite("GitHubSession")
struct SessionTests {
    static let tokenResponse = HTTPResponse.json(#"""
    {"access_token":"ghu_new","token_type":"bearer","scope":"","expires_in":28800,
     "refresh_token":"ghr_new","refresh_token_expires_in":15811200}
    """#)

    func makeSession(
        _ transport: MockTransport,
        store: InMemoryCredentialStore = InMemoryCredentialStore(),
        clock: TestClock
    ) -> GitHubSession {
        let flow = GitHubDeviceFlow(
            clientID: "Iv1.client", scopes: [], configuration: .githubDotCom, transport: transport,
            sleep: { _ in }
        )
        return GitHubSession(deviceFlow: flow, store: store, now: { clock.now })
    }

    @Test("Signs in with device flow and saves the token")
    func signIn() async throws {
        let transport = MockTransport([DeviceFlowTests.codeResponse, Self.tokenResponse])
        let store = InMemoryCredentialStore()
        let clock = TestClock()
        let session = makeSession(transport, store: store, clock: clock)
        let shown = ShownCode()

        let credential = try await session.signIn { authorization in
            shown.set(authorization.userCode)
        }

        #expect(shown.value == "WDJB-MJHT")
        #expect(credential.token == GitHubToken("ghu_new"))
        #expect(credential.expiresAt == clock.now.addingTimeInterval(28800))
        #expect(credential.refreshToken == GitHubToken("ghr_new"))
        #expect(await store.load() == credential)
        #expect(try await session.token() == GitHubToken("ghu_new"))
        #expect(await transport.requests.count == 2)
    }

    @Test("Loads the saved token on first use and doesn't renew a fresh one")
    func loadsSaved() async throws {
        let clock = TestClock()
        let saved = GitHubStoredCredential(
            token: GitHubToken("ghu_saved"), expiresAt: clock.now.addingTimeInterval(3600),
            refreshToken: GitHubToken("ghr_saved"), refreshTokenExpiresAt: clock.now.addingTimeInterval(86400)
        )
        let transport = MockTransport([])
        let session = makeSession(transport, store: InMemoryCredentialStore(saved), clock: clock)

        #expect(try await session.token() == GitHubToken("ghu_saved"))
        #expect(await transport.requests.isEmpty)
    }

    @Test("Renews a token about to expire, once for concurrent requests")
    func renews() async throws {
        let clock = TestClock()
        let saved = GitHubStoredCredential(
            token: GitHubToken("ghu_old"), expiresAt: clock.now.addingTimeInterval(60),
            refreshToken: GitHubToken("ghr_old"), refreshTokenExpiresAt: clock.now.addingTimeInterval(86400)
        )
        let store = InMemoryCredentialStore(saved)
        let transport = MockTransport([Self.tokenResponse])
        let session = makeSession(transport, store: store, clock: clock)

        async let first = session.token()
        async let second = session.token()
        let tokens = try await [first, second]

        #expect(tokens == [GitHubToken("ghu_new"), GitHubToken("ghu_new")])
        let requests = await transport.requests
        #expect(requests.count == 1)
        let body = String(decoding: try #require(requests.first?.body), as: UTF8.self)
        #expect(body == "client_id=Iv1.client&grant_type=refresh_token&refresh_token=ghr_old")
        #expect(await store.load()?.refreshToken == GitHubToken("ghr_new"))
    }

    @Test("Asks for a new sign-in when the token expired and can't be renewed")
    func expired() async throws {
        let clock = TestClock()
        let saved = GitHubStoredCredential(
            token: GitHubToken("ghu_old"), expiresAt: clock.now.addingTimeInterval(-1),
            refreshToken: GitHubToken("ghr_old"), refreshTokenExpiresAt: clock.now.addingTimeInterval(-1)
        )
        let session = makeSession(MockTransport([]), store: InMemoryCredentialStore(saved), clock: clock)

        await #expect(throws: GitHubError.unauthorized(message: "The sign-in expired")) {
            _ = try await session.token()
        }
    }

    @Test("Uses a token that expires soon while it can't be renewed")
    func expiringWithoutRefresh() async throws {
        let clock = TestClock()
        let saved = GitHubStoredCredential(token: GitHubToken("ghu_old"), expiresAt: clock.now.addingTimeInterval(60))
        let session = makeSession(MockTransport([]), store: InMemoryCredentialStore(saved), clock: clock)

        #expect(try await session.token() == GitHubToken("ghu_old"))
        clock.advance(by: 120)
        await #expect(throws: GitHubError.self) {
            _ = try await session.token()
        }
    }

    @Test("Reports a refused renewal")
    func refusedRenewal() async throws {
        let clock = TestClock()
        let saved = GitHubStoredCredential(
            token: GitHubToken("ghu_old"), expiresAt: clock.now,
            refreshToken: GitHubToken("ghr_revoked")
        )
        let transport = MockTransport([.json(#"{"error":"bad_refresh_token","error_description":"The refresh token passed is incorrect or expired."}"#)])
        let session = makeSession(transport, store: InMemoryCredentialStore(saved), clock: clock)

        await #expect(throws: GitHubError.deviceFlow(.other(
            code: "bad_refresh_token", description: "The refresh token passed is incorrect or expired."
        ))) {
            _ = try await session.token()
        }
    }

    @Test("Signs in with a personal access token and signs out")
    func personalTokenAndSignOut() async throws {
        let store = InMemoryCredentialStore()
        let session = makeSession(MockTransport([]), store: store, clock: TestClock())

        try await session.signIn(with: GitHubToken("ghp_personal"))
        #expect(try await session.token() == GitHubToken("ghp_personal"))
        #expect(await store.load()?.expiresAt == nil)

        try await session.signOut()
        #expect(try await session.token() == nil)
        #expect(await store.load() == nil)
    }

    @Test("Feeds a client with its token")
    func client() async throws {
        let transport = MockTransport([.json(Fixtures.user)])
        let session = makeSession(
            MockTransport([]), store: InMemoryCredentialStore(GitHubStoredCredential(token: GitHubToken("ghp_x"))),
            clock: TestClock()
        )
        let client = GitHubClient(credentials: session, transport: transport)

        _ = try await client.authenticatedUser()

        #expect(await transport.requests.first?.headers["Authorization"] == "Bearer ghp_x")
    }

    @Test("Stores credentials as JSON without losing anything")
    func codable() throws {
        let credential = GitHubStoredCredential(
            token: GitHubToken("ghu_a"), expiresAt: Date(timeIntervalSince1970: 1_800_028_800),
            refreshToken: GitHubToken("ghr_b"), refreshTokenExpiresAt: Date(timeIntervalSince1970: 1_815_811_200)
        )
        let data = try GitHubJSON.encode(credential)
        #expect(try GitHubJSON.decode(GitHubStoredCredential.self, from: data) == credential)
    }

    #if canImport(Security) && os(macOS)
    @Test("Saves, reads and deletes a keychain item")
    func keychain() async throws {
        let store = KeychainCredentialStore(service: "io.github.thorfuchs.SwiftGitHub.tests", account: UUID().uuidString)
        let credential = GitHubStoredCredential(token: GitHubToken("ghu_keychain"), expiresAt: Date(timeIntervalSince1970: 1_800_000_000))

        #expect(try await store.load() == nil)
        try await store.save(credential)
        #expect(try await store.load() == credential)
        try await store.save(GitHubStoredCredential(token: GitHubToken("ghu_second")))
        #expect(try await store.load()?.token == GitHubToken("ghu_second"))
        try await store.delete()
        #expect(try await store.load() == nil)
        try await store.delete()
    }
    #endif
}

@Suite("Token renewal")
struct RenewalTests {
    @Test("Renews a token with its refresh token")
    func refresh() async throws {
        let transport = MockTransport([SessionTests.tokenResponse])
        let flow = GitHubDeviceFlow(clientID: "Iv1.client", transport: transport)

        let token = try await flow.refresh(GitHubToken("ghr_old"))

        #expect(token.token == GitHubToken("ghu_new"))
        #expect(token.refreshToken == GitHubToken("ghr_new"))
        #expect(token.refreshTokenExpiresIn == .seconds(15_811_200))
        let request = try #require(await transport.requests.first)
        #expect(request.url.absoluteString == "https://github.com/login/oauth/access_token")
    }

    @Test("Keeps tokens out of JSON descriptions")
    func tokenCoding() throws {
        let data = try GitHubJSON.encode(GitHubToken("ghu_x"))
        #expect(String(decoding: data, as: UTF8.self) == #""ghu_x""#)
        #expect(try GitHubJSON.decode(GitHubToken.self, from: data) == GitHubToken("ghu_x"))
    }
}
