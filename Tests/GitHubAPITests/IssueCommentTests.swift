// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import GitHubAPI

@Suite("Issue comments")
struct IssueCommentTests {
    static let root = "https://api.github.com/repos/octocat/Hello-World"

    /// The comment's ID and the issue's number differ on purpose.
    static func comment(
        id: Int = 5_001, issue: Int = 7, repository: String = "octocat/Hello-World",
        user: String? = #"{"login":"octocat","id":1}"#, body: String? = #""Me too""#,
        updatedAt: String = "2026-12-13T16:53:34Z"
    ) -> String {
        let userField = user.map { #""user":\#($0),"# } ?? ""
        let bodyField = body.map { #""body":\#($0),"# } ?? ""
        return #"""
        {"id":\#(id),"node_id":"MDEyOklzc3VlQ29tbWVudDE=","url":"\#(root)/issues/comments/\#(id)",
         "html_url":"https://github.com/\#(repository)/issues/\#(issue)#issuecomment-\#(id)",
         "issue_url":"https://api.github.com/repos/\#(repository)/issues/\#(issue)",
         \#(userField)\#(bodyField)"author_association":"MEMBER",
         "created_at":"2026-12-13T16:53:34Z","updated_at":"\#(updatedAt)"}
        """#
    }

    static func next(_ page: Int) -> [String: String] {
        ["Link": "<\(root)/issues/7/comments?per_page=100&page=\(page)>; rel=\"next\""]
    }

    func list(_ client: GitHubClient) async throws -> GitHubPage<GitHubIssueComment> {
        try await client.issueComments(owner: "octocat", repository: "Hello-World", number: 7)
    }

    func create(_ client: GitHubClient) async throws -> GitHubIssueComment {
        try await client.createIssueComment(owner: "octocat", repository: "Hello-World", number: 7, body: "Me too")
    }

    // MARK: - Reading

    @Test("Reads identity, origin, author, text and times")
    func fields() async throws {
        let transport = MockTransport([.json("[\(Self.comment(updatedAt: "2026-12-14T09:10:11Z"))]")])
        let page = try await list(GitHubClient(token: nil, transport: transport))

        let comment = try #require(page.items.first)
        #expect(comment.id == 5_001)
        #expect(comment.author == GitHubUser(id: 1, login: "octocat"))
        #expect(comment.body == "Me too")
        #expect(comment.createdAt == Date(timeIntervalSince1970: 1_797_180_814))
        #expect(comment.updatedAt == Date(timeIntervalSince1970: 1_797_239_411))
        #expect(comment.issueURL.absoluteString == Self.root + "/issues/7")
        #expect(comment.htmlURL.absoluteString == "https://github.com/octocat/Hello-World/issues/7#issuecomment-5001")
        #expect(comment.issueNumber == 7)
        #expect(comment.repositoryFullName == "octocat/Hello-World")
        #expect(!page.hasNextPage)
        let request = try #require(await transport.requests.first)
        #expect(request.method == .get)
        #expect(request.url.absoluteString == Self.root + "/issues/7/comments?per_page=100")
    }

    @Test("Accepts comments without an author or text", arguments: [nil, "null"] as [String?])
    func missingFields(value: String?) async throws {
        let json = "[\(Self.comment(user: value, body: value)),\(Self.comment(id: 5_002, body: #""""#))]"
        let items = try await list(GitHubClient(token: nil, transport: MockTransport([.json(json)]))).items

        #expect(items.map(\.author?.id) == [nil, 1])
        #expect(items.map(\.body) == [nil, ""])
    }

    @Test("Rejects a comment without its identity or origin", arguments: ["id", "issue_url", "created_at", "updated_at"])
    func malformed(key: String) async throws {
        let json = Self.comment().replacingOccurrences(of: "\"\(key)\":", with: "\"other\":")
        let client = GitHubClient(token: nil, transport: MockTransport([.json(json)]))
        await #expect(throws: GitHubError.self) {
            _ = try await client.issueComment(owner: "octocat", repository: "Hello-World", id: 5_001)
        }
    }

    @Test("Sends the time in UTC and limits the page size", arguments: [
        (nil, 0, "per_page=1"), (Date(timeIntervalSince1970: 1_797_239_411.9), 500, "since=2026-12-14T09:10:11Z&per_page=100"),
    ] as [(Date?, Int, String)])
    func query(since: Date?, perPage: Int, query: String) async throws {
        let transport = MockTransport([.json("[]")])
        let client = GitHubClient(token: nil, transport: transport)

        _ = try await client.issueComments(
            owner: "octocat", repository: "Hello-World", number: 7, since: since, perPage: perPage
        )

        #expect(await transport.requests.first?.url.query == query)
    }

    @Test("Follows short and empty pages as long as GitHub names a next one")
    func shortPages() async throws {
        let transport = MockTransport([
            .json("[\(Self.comment(id: 5_001))]", headers: Self.next(2)),
            .json("[]", headers: Self.next(3)),
            .json("[\(Self.comment(id: 5_003))]"),
        ])
        let client = GitHubClient(token: nil, transport: transport)

        let comments = try await client.allItems(from: list(client))

        #expect(comments.map(\.id) == [5_001, 5_003])
        #expect(await transport.requests.map(\.url.query) == [
            "per_page=100", "per_page=100&page=2", "per_page=100&page=3",
        ])
    }

    @Test("Keeps repeated IDs and shows the later state of an edited comment")
    func repeatedIDs() async throws {
        let transport = MockTransport([
            .json("[\(Self.comment(id: 5_001)),\(Self.comment(id: 5_002))]", headers: Self.next(2)),
            .json("[\(Self.comment(id: 5_002, body: #""Fixed""#, updatedAt: "2026-12-14T09:10:11Z")),\(Self.comment(id: 5_003))]"),
        ])
        let client = GitHubClient(token: nil, transport: transport)

        let comments = try await client.allItems(from: list(client))

        #expect(comments.map(\.id) == [5_001, 5_002, 5_002, 5_003])
        #expect(comments[1].body == "Me too")
        #expect(comments[2].body == "Fixed")
        #expect(comments[2].createdAt == comments[1].createdAt)
        #expect(comments[2].updatedAt > comments[2].createdAt)
    }

    @Test("Never follows a next page to another origin", arguments: [
        "https://example.com/repos/octocat/Hello-World/issues/7/comments?page=2",
        "http://api.github.com/repos/octocat/Hello-World/issues/7/comments?page=2",
        "https://api.github.com:8443/repos/octocat/Hello-World/issues/7/comments?page=2",
    ])
    func foreignNextPage(next: String) async throws {
        let transport = MockTransport([.json("[\(Self.comment())]", headers: ["Link": "<\(next)>; rel=\"next\""])])
        let client = GitHubClient(token: GitHubToken("synthetic"), transport: transport)
        let first = try await list(client)

        await #expect(throws: GitHubError.self) { _ = try await client.nextPage(after: first) }

        #expect(await transport.requests.count == 1)
    }

    @Test("Stops at the limit without asking for more")
    func limit() async throws {
        let transport = MockTransport([
            .json("[\(Self.comment(id: 5_001)),\(Self.comment(id: 5_002))]", headers: Self.next(2)),
        ])
        let client = GitHubClient(token: nil, transport: transport)

        #expect(try await client.allItems(from: list(client), limit: 1).map(\.id) == [5_001])
        #expect(await transport.requests.count == 1)
    }

    // MARK: - Lookup

    @Test("Looks a comment up by its ID and tells its issue")
    func lookup() async throws {
        let transport = MockTransport([.json(Self.comment(id: 5_000_000_001, issue: 8))])
        let client = GitHubClient(token: nil, transport: transport)

        let comment = try await client.issueComment(owner: "octocat", repository: "Hello-World", id: 5_000_000_001)

        #expect(comment.id == 5_000_000_001)
        #expect(comment.belongs(toIssue: 8, owner: "Octocat", repository: "hello-world"))
        #expect(!comment.belongs(toIssue: 7, owner: "octocat", repository: "Hello-World"))
        #expect(!comment.belongs(toIssue: 8, owner: "octocat", repository: "Spoon-Knife"))
        #expect(!comment.belongs(toIssue: 8, owner: "hubot", repository: "Hello-World"))
        #expect(await transport.requests.first?.url.absoluteString == Self.root + "/issues/comments/5000000001")
    }

    @Test("Reads the origin from the issue's address only", arguments: [
        ("https://github.example.com/api/v3/repos/octocat/Hello-World/issues/7", 7),
        ("https://api.github.com/repos/octocat/Hello-World/pulls/7", nil),
        ("https://api.github.com/repos/octocat/Hello-World/issues/x", nil),
        ("https://api.github.com/issues/7", nil),
    ] as [(String, Int?)])
    func origin(address: String, number: Int?) throws {
        let comment = GitHubIssueComment(
            id: 5_001, issueURL: try #require(URL(string: address)),
            htmlURL: try #require(URL(string: "https://github.com/octocat/Hello-World/issues/7#issuecomment-5001")),
            createdAt: .distantPast, updatedAt: .distantPast
        )
        #expect(comment.issueNumber == number)
        #expect(comment.repositoryFullName == (number == nil ? nil : "octocat/Hello-World"))
        #expect(comment.belongs(toIssue: 7, owner: "octocat", repository: "Hello-World") == (number == 7))
    }

    // MARK: - Errors

    static let refusals: [(HTTPResponse, GitHubError)] = [
        (.json(#"{"message":"Bad credentials"}"#, status: 401), .unauthorized(message: "Bad credentials")),
        (.json(#"{"message":"No access"}"#, status: 403), .forbidden(message: "No access")),
        (.json(#"{"message":"Not Found"}"#, status: 404), .notFound(message: "Not Found")),
        (.json(#"{"message":"Gone"}"#, status: 410), .http(statusCode: 410, message: "Gone")),
        (.json(#"{"message":"Spam"}"#, status: 422), .validationFailed(message: "Spam")),
        (.json("{}", status: 429), .rateLimited(rateLimit: nil, retryAfter: nil)),
        (.json("{}", status: 403, headers: ["Retry-After": "30"]), .rateLimited(rateLimit: nil, retryAfter: .seconds(30))),
    ]

    @Test("Keeps the client's errors for every operation and sends each request once", arguments: refusals)
    func refused(response: HTTPResponse, expected: GitHubError) async throws {
        let transport = MockTransport([response, response, response])
        let client = GitHubClient(token: nil, transport: transport)

        await #expect(throws: expected) { _ = try await list(client) }
        await #expect(throws: expected) {
            _ = try await client.issueComment(owner: "octocat", repository: "Hello-World", id: 5_001)
        }
        await #expect(throws: expected) { _ = try await create(client) }
        #expect(await transport.requests.count == 3)
    }

    @Test("Reports an error on a later page instead of ending the list")
    func laterPageFails() async throws {
        let limit = ["X-RateLimit-Limit": "60", "X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "1797239411"]
        let transport = MockTransport([
            .json("[\(Self.comment())]", headers: Self.next(2)), .json("{}", status: 403, headers: limit),
        ])
        let client = GitHubClient(token: nil, transport: transport)
        let expected = GitHubRateLimit(limit: 60, remaining: 0, resetDate: Date(timeIntervalSince1970: 1_797_239_411))

        await #expect(throws: GitHubError.rateLimited(rateLimit: expected, retryAfter: nil)) {
            _ = try await client.allItems(from: list(client))
        }
        #expect(await client.rateLimit == expected)
        #expect(await transport.requests.count == 2)
    }

    @Test("Stops between pages when the task is cancelled")
    func cancelledBetweenPages() async throws {
        let transport = MockTransport([
            .json("[\(Self.comment())]", headers: Self.next(2)), .json("[\(Self.comment())]", headers: Self.next(3)),
        ])
        let client = GitHubClient(token: nil, transport: transport)
        let first = try await list(client)

        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await client.allItems(from: first)
        }

        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(await transport.requests.count <= 2)
    }

    // MARK: - Writing

    @Test("Creates a comment with exactly the given text")
    func createComment() async throws {
        let transport = MockTransport([.json(Self.comment(), status: 201)])
        let client = GitHubClient(token: nil, transport: transport)

        let comment = try await client.createIssueComment(
            owner: "octocat", repository: "Hello-World", number: 7, body: "Line 1\nüber \"quotes\" 🎉"
        )

        #expect(comment.id == 5_001)
        #expect(comment.belongs(toIssue: 7, owner: "octocat", repository: "Hello-World"))
        let request = try #require(await transport.requests.first)
        #expect(request.method == .post)
        #expect(request.url.absoluteString == Self.root + "/issues/7/comments")
        #expect(request.headers["Content-Type"] == "application/json")
        #expect(request.bodyObject == ["body": "Line 1\nüber \"quotes\" 🎉"])
    }

    @Test("Sends an interrupted create once and throws the transport's error")
    func interruptedCreate() async throws {
        let transport = LostResponseTransport()
        let error = await #expect(throws: URLError.self) {
            _ = try await create(GitHubClient(token: nil, transport: transport))
        }
        #expect(error?.code == .networkConnectionLost)
        #expect(await transport.requests.count == 1)
    }

    @Test("Sends a create with an unclear answer once", arguments: [
        HTTPResponse.json("{}", status: 502), .json("<html>", status: 201), .json("{}", status: 201),
    ])
    func unclearCreate(response: HTTPResponse) async throws {
        let transport = MockTransport([response])
        await #expect(throws: GitHubError.self) {
            _ = try await create(GitHubClient(token: nil, transport: transport))
        }
        #expect(await transport.requests.count == 1)
    }

    @Test("Passes cancellation of a create through")
    func cancelledCreate() async throws {
        let transport = LostResponseTransport(CancellationError())
        await #expect(throws: CancellationError.self) {
            _ = try await create(GitHubClient(token: nil, transport: transport))
        }
        #expect(await transport.requests.count == 1)
    }

    @Test("Sends nothing if the task is already cancelled")
    func cancelledBeforeCreate() async throws {
        let transport = MockTransport([.json(Self.comment(), status: 201)])
        let client = GitHubClient(token: nil, transport: transport)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await create(client)
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(await transport.requests.isEmpty)
    }
}
