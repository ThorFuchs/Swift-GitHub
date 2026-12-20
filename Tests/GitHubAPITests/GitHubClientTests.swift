// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import GitHubAPI

@Suite("GitHubClient")
struct GitHubClientTests {
    @Test("Sends the token and GitHub's required headers")
    func headers() async throws {
        let transport = MockTransport([.json(Fixtures.user)])
        let client = GitHubClient(token: GitHubToken("secret"), transport: transport)

        let user = try await client.authenticatedUser()

        #expect(user.login == "octocat")
        #expect(user.name == "The Octocat")
        #expect(user.avatarURL == URL(string: "https://avatars.githubusercontent.com/u/1?v=4"))
        let request = try #require(await transport.requests.first)
        #expect(request.method == .get)
        #expect(request.url.absoluteString == "https://api.github.com/user")
        #expect(request.headers["Authorization"] == "Bearer secret")
        #expect(request.headers["Accept"] == "application/vnd.github+json")
        #expect(request.headers["X-GitHub-Api-Version"] == "2022-11-28")
        #expect(request.headers["User-Agent"] == "Swift-GitHub")
        #expect(request.body == nil)
    }

    @Test("Reports cancellation as cancellation, not as an invalid response")
    func cancelledDecoding() async throws {
        let transport = MockTransport([.json(Fixtures.user)])
        let client = GitHubClient(token: GitHubToken("secret"), transport: transport)

        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await client.authenticatedUser()
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }

    @Test("Sends no Authorization header without a token")
    func anonymous() async throws {
        let transport = MockTransport([.json(Fixtures.repository())])
        let client = GitHubClient(token: nil, transport: transport)

        _ = try await client.repository(owner: "octocat", name: "Hello-World")

        let request = try #require(await transport.requests.first)
        #expect(request.headers["Authorization"] == nil)
        #expect(request.url.absoluteString == "https://api.github.com/repos/octocat/Hello-World")
    }

    @Test("Asks the credential provider for every request")
    func credentialProvider() async throws {
        let transport = MockTransport([.json(Fixtures.user), .json(Fixtures.user)])
        let client = GitHubClient(credentials: RotatingProvider(), transport: transport)

        _ = try await client.authenticatedUser()
        _ = try await client.authenticatedUser()

        let requests = await transport.requests
        let tokens = requests.map { $0.headers["Authorization"] }
        #expect(tokens == ["Bearer token-1", "Bearer token-2"])
    }

    @Test("Keeps the path of a GitHub Enterprise Server API root")
    func enterpriseBasePath() async throws {
        let transport = MockTransport([.json(Fixtures.user)])
        let configuration = GitHubConfiguration(
            apiBaseURL: URL(string: "https://ghe.example.com/api/v3/")!,
            webBaseURL: URL(string: "https://ghe.example.com")!,
            userAgent: "CodeDocs"
        )
        let client = GitHubClient(token: nil, configuration: configuration, transport: transport)

        _ = try await client.authenticatedUser()

        let request = try #require(await transport.requests.first)
        #expect(request.url.absoluteString == "https://ghe.example.com/api/v3/user")
        #expect(request.headers["User-Agent"] == "CodeDocs")
    }

    @Test("Records the rate limit of the latest response")
    func rateLimit() async throws {
        let transport = MockTransport([.json(Fixtures.user, headers: [
            "X-RateLimit-Limit": "5000",
            "X-RateLimit-Remaining": "4999",
            "X-RateLimit-Used": "1",
            "X-RateLimit-Reset": "1797180000",
            "X-RateLimit-Resource": "core",
        ])])
        let client = GitHubClient(token: nil, transport: transport)

        _ = try await client.authenticatedUser()

        let limit = try #require(await client.rateLimit)
        #expect(limit == GitHubRateLimit(
            limit: 5000, remaining: 4999, used: 1,
            resetDate: Date(timeIntervalSince1970: 1_797_180_000), resource: "core"
        ))
    }

    static let errorCases: [(Int, [String: String], GitHubError)] = [
        (401, [:], .unauthorized(message: "Bad credentials")),
        (403, [:], .forbidden(message: "Bad credentials")),
        (404, [:], .notFound(message: "Bad credentials")),
        (409, [:], .conflict(message: "Bad credentials")),
        (422, [:], .validationFailed(message: "Bad credentials")),
        (500, [:], .http(statusCode: 500, message: "Bad credentials")),
        (429, ["Retry-After": "60"], .rateLimited(rateLimit: nil, retryAfter: .seconds(60))),
        (403, ["Retry-After": "30"], .rateLimited(rateLimit: nil, retryAfter: .seconds(30))),
    ]

    @Test("Maps status codes to errors", arguments: errorCases)
    func errors(status: Int, headers: [String: String], expected: GitHubError) async throws {
        let body = #"{"message":"Bad credentials","documentation_url":"https://docs.github.com/rest"}"#
        let transport = MockTransport([.json(body, status: status, headers: headers)])
        let client = GitHubClient(token: nil, transport: transport)

        await #expect(throws: expected) {
            _ = try await client.authenticatedUser()
        }
    }

    @Test("Reports an exhausted primary rate limit")
    func primaryRateLimit() async throws {
        let transport = MockTransport([.json(#"{"message":"API rate limit exceeded"}"#, status: 403, headers: [
            "x-ratelimit-limit": "60",
            "x-ratelimit-remaining": "0",
            "x-ratelimit-reset": "1797180000",
        ])])
        let client = GitHubClient(token: nil, transport: transport)

        let expected = GitHubError.rateLimited(
            rateLimit: GitHubRateLimit(limit: 60, remaining: 0, resetDate: Date(timeIntervalSince1970: 1_797_180_000)),
            retryAfter: nil
        )
        await #expect(throws: expected) {
            _ = try await client.authenticatedUser()
        }
    }

    @Test("Follows Link headers from page to page")
    func pagination() async throws {
        let next = "https://api.github.com/user/repos?sort=pushed&per_page=2&page=2"
        let transport = MockTransport([
            .json("[\(Fixtures.repository(id: 1, name: "a")),\(Fixtures.repository(id: 2, name: "b"))]", headers: [
                "Link": #"<\#(next)>; rel="next", <https://api.github.com/user/repos?page=2>; rel="last""#,
            ]),
            .json("[\(Fixtures.repository(id: 3, name: "c"))]"),
        ])
        let client = GitHubClient(token: nil, transport: transport)

        let first = try await client.repositories(perPage: 2)
        #expect(first.items.map(\.name) == ["a", "b"])
        #expect(first.hasNextPage)

        let all = try await client.allItems(from: first)

        #expect(all.map(\.id) == [1, 2, 3])
        let requests = await transport.requests
        let urls = requests.map(\.url.absoluteString)
        #expect(urls == ["https://api.github.com/user/repos?sort=pushed&per_page=2", next])
    }

    @Test("Stops collecting at the limit")
    func paginationLimit() async throws {
        let page = "[\(Fixtures.repository(id: 1, name: "a")),\(Fixtures.repository(id: 2, name: "b"))]"
        let transport = MockTransport([
            .json(page, headers: ["Link": #"<https://api.github.com/user/repos?page=2>; rel="next""#]),
        ])
        let client = GitHubClient(token: nil, transport: transport)

        let first = try await client.repositories()
        let items = try await client.allItems(from: first, limit: 1)

        #expect(items.map(\.id) == [1])
        #expect(await transport.requests.count == 1)
    }

    @Test("Never sends the token to another host")
    func foreignHost() async throws {
        let transport = MockTransport([])
        let client = GitHubClient(token: GitHubToken("secret"), transport: transport)
        let page = GitHubPage<GitHubRepository>(items: [], nextURL: URL(string: "https://evil.example.com/user/repos"))

        await #expect(throws: GitHubError.self) {
            _ = try await client.nextPage(after: page)
        }
        #expect(await transport.requests.isEmpty)
    }

    @Test("Never shows the token in descriptions")
    func tokenRedaction() {
        let token = GitHubToken("ghp_secret")
        #expect(!String(describing: token).contains("secret"))
        #expect(!String(reflecting: token).contains("secret"))
    }

    @Test("Creates a repository")
    func createRepository() async throws {
        let transport = MockTransport([.json(Fixtures.repository(name: "notes"), status: 201)])
        let client = GitHubClient(token: GitHubToken("secret"), transport: transport)

        let repository = try await client.createRepository(name: "notes", isPrivate: true)

        #expect(repository.name == "notes")
        let request = try #require(await transport.requests.first)
        #expect(request.method == .post)
        #expect(request.url.absoluteString == "https://api.github.com/user/repos")
        #expect(request.headers["Content-Type"] == "application/json")
        let body = String(decoding: try #require(request.body), as: UTF8.self)
        #expect(body == #"{"name":"notes","private":true,"auto_init":true}"#)
    }
}

actor RotatingProvider: GitHubCredentialProvider {
    var count = 0

    func token() async throws -> GitHubToken? {
        count += 1
        return GitHubToken("token-\(count)")
    }
}

@Suite("Link header")
struct LinkHeaderTests {
    @Test("Finds the next URL among other relations")
    func next() {
        let header = #"<https://api.github.com/x?page=1>; rel="prev", <https://api.github.com/x?page=3>; rel="next""#
        #expect(LinkHeader.nextURL(in: header) == URL(string: "https://api.github.com/x?page=3"))
    }

    @Test("Has no next URL on the last page")
    func last() {
        #expect(LinkHeader.nextURL(in: #"<https://api.github.com/x?page=1>; rel="first""#) == nil)
        #expect(LinkHeader.nextURL(in: nil) == nil)
        #expect(LinkHeader.nextURL(in: "garbage") == nil)
    }
}
