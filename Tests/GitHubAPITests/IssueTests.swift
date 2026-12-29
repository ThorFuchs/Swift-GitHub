// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import GitHubAPI

@Suite("Issues")
struct IssueTests {
    static let root = "https://api.github.com/repos/octocat/Hello-World"

    @Test("Reads issues and pull requests from a mixed list")
    func mixedList() async throws {
        let milestone = Fixtures.milestone(id: 1_002_604, number: 4)
        let transport = MockTransport([.json("""
        [\(Fixtures.issue(id: 9_001, number: 7, body: "null", milestone: milestone)),
         \(Fixtures.issue(id: 9_002, number: 8, state: "closed", pullRequest: true)),
         \(Fixtures.issue(id: 9_003, number: 9, state: "closed", milestone: nil))]
        """)])
        let client = GitHubClient(token: nil, transport: transport)

        let page = try await client.issues(owner: "octocat", repository: "Hello-World", state: .all)

        #expect(page.items.map(\.id) == [9_001, 9_002, 9_003])
        #expect(page.items.map(\.number) == [7, 8, 9])
        #expect(page.items.map(\.isPullRequest) == [false, true, false])
        #expect(page.items.map(\.state) == [.open, .closed, .closed])
        #expect(page.items.map(\.body) == [nil, "It fails.", "It fails."])
        #expect(page.items.map(\.milestone) == [
            GitHubMilestoneReference(id: 1_002_604, number: 4, title: "v1.0"), nil, nil,
        ])
        #expect(page.items[0].htmlURL.absoluteString == "https://github.com/octocat/Hello-World/issues/7")
        #expect(page.items[0].updatedAt == Date(timeIntervalSince1970: 1_797_239_411))
        #expect(!page.hasNextPage)
        let request = try #require(await transport.requests.first)
        #expect(request.method == .get)
        #expect(request.url.absoluteString == Self.root + "/issues?state=all&per_page=100")
    }

    @Test("Follows a first page of pull requests to a real issue")
    func pullRequestsOnlyPage() async throws {
        let next = Self.root + "/issues?state=open&per_page=2&page=2"
        let transport = MockTransport([
            .json("[\(Fixtures.issue(number: 1, pullRequest: true)),\(Fixtures.issue(number: 2, pullRequest: true))]",
                  headers: ["Link": "<\(next)>; rel=\"next\""]),
            .json("[\(Fixtures.issue(number: 3))]"),
        ])
        let client = GitHubClient(token: nil, transport: transport)

        let first = try await client.issues(owner: "octocat", repository: "Hello-World", state: .open, perPage: 2)
        #expect(first.items.map(\.isPullRequest) == [true, true])
        #expect(first.hasNextPage)
        let second = try #require(try await client.nextPage(after: first))

        #expect(second.items.filter { !$0.isPullRequest }.map(\.number) == [3])
        #expect(try await client.nextPage(after: second) == nil)
        #expect(await transport.requests.map(\.url.absoluteString) == [Self.root + "/issues?state=open&per_page=2", next])
    }

    @Test("Collects the issues behind pages with and without pull requests")
    func mixedPages() async throws {
        func link(_ page: Int) -> [String: String] {
            ["Link": "<\(Self.root)/issues?state=all&per_page=3&page=\(page)>; rel=\"next\""]
        }
        func pull(_ number: Int) -> String { Fixtures.issue(id: 9_000 + number, number: number, pullRequest: true) }
        func issue(_ number: Int) -> String { Fixtures.issue(id: 9_000 + number, number: number) }
        let transport = MockTransport([
            .json("[\(pull(10)),\(pull(9)),\(pull(8))]", headers: link(3)),
            .json("[\(pull(7)),\(issue(6)),\(issue(5))]"),
        ])
        let client = GitHubClient(token: nil, transport: transport)

        var numbers: [Int] = []
        var page: GitHubPage<GitHubIssue>? = try await client.issues(
            owner: "octocat", repository: "Hello-World", state: .all, perPage: 3
        )
        while let current = page {
            numbers += current.items.filter { !$0.isPullRequest }.map(\.number)
            page = try await client.nextPage(after: current)
        }

        #expect(numbers == [6, 5])
        #expect(await transport.requests.count == 2)
    }

    @Test("Reports an error on a later page instead of ending the list")
    func laterPageFails() async throws {
        let transport = MockTransport([
            .json("[\(Fixtures.issue())]", headers: ["Link": "<\(Self.root)/issues?page=2>; rel=\"next\""]),
            .json("{}", status: 502),
        ])
        let client = GitHubClient(token: nil, transport: transport)
        let first = try await client.issues(owner: "octocat", repository: "Hello-World", state: .all)
        await #expect(throws: GitHubError.http(statusCode: 502, message: nil)) {
            _ = try await client.allItems(from: first)
        }
    }

    @Test("Sends state, milestone and page size", arguments: [
        (GitHubStateFilter.open, nil, 0, "state=open&per_page=1"),
        (.closed, .number(4), 50, "state=closed&milestone=4&per_page=50"),
        (.all, .any, 500, "state=all&milestone=*&per_page=100"),
        (.all, .unassigned, 100, "state=all&milestone=none&per_page=100"),
    ] as [(GitHubStateFilter, GitHubMilestoneFilter?, Int, String)])
    func filters(state: GitHubStateFilter, milestone: GitHubMilestoneFilter?, perPage: Int, query: String) async throws {
        let transport = MockTransport([.json("[]")])
        let client = GitHubClient(token: nil, transport: transport)

        let page = try await client.issues(
            owner: "octocat", repository: "Hello-World", state: state, milestone: milestone, perPage: perPage
        )

        #expect(page.items.isEmpty)
        #expect(await transport.requests.first?.url.query == query)
    }

    @Test("Looks up an issue by number and tells pull requests apart")
    func lookup() async throws {
        let transport = MockTransport([
            .json(Fixtures.issue(id: 9_001, number: 7, state: "closed")),
            .json(Fixtures.issue(id: 9_002, number: 8, pullRequest: true)),
        ])
        let client = GitHubClient(token: nil, transport: transport)

        let issue = try await client.issue(owner: "octocat", repository: "Hello-World", number: 7)
        let pullRequest = try await client.issue(owner: "octocat", repository: "Hello-World", number: 8)

        #expect(issue.id == 9_001)
        #expect(issue.state == .closed)
        #expect(!issue.isPullRequest)
        #expect(pullRequest.isPullRequest)
        #expect(await transport.requests.map(\.url.absoluteString) == [Self.root + "/issues/7", Self.root + "/issues/8"])
    }

    @Test("Reports missing and deleted issues", arguments: [
        (404, GitHubError.notFound(message: "Gone")), (410, .http(statusCode: 410, message: "Gone")),
    ])
    func missing(status: Int, expected: GitHubError) async throws {
        let client = GitHubClient(token: nil, transport: MockTransport([.json(#"{"message":"Gone"}"#, status: status)]))
        await #expect(throws: expected) {
            _ = try await client.issue(owner: "octocat", repository: "Hello-World", number: 7)
        }
    }

    @Test("Rejects an issue without an identity")
    func malformed() async throws {
        let client = GitHubClient(token: nil, transport: MockTransport([.json(#"{"title":"x"}"#)]))
        await #expect(throws: GitHubError.self) {
            _ = try await client.issue(owner: "octocat", repository: "Hello-World", number: 7)
        }
    }

    // MARK: - Writing

    static let updates: [(GitHubIssueUpdate, String)] = [
        (GitHubIssueUpdate(state: .closed), #"{"state":"closed"}"#),
        (GitHubIssueUpdate(state: .open), #"{"state":"open"}"#),
        (GitHubIssueUpdate(milestone: .set(7)), #"{"milestone":7}"#),
        (GitHubIssueUpdate(milestone: .clear), #"{"milestone":null}"#),
        (GitHubIssueUpdate(title: "Review inputs"), #"{"title":"Review inputs"}"#),
        (GitHubIssueUpdate(body: .set("Text")), #"{"body":"Text"}"#),
        (GitHubIssueUpdate(body: .clear), #"{"body":null}"#),
    ]

    @Test("Sends only the changed fields", arguments: updates)
    func sparseUpdate(update: GitHubIssueUpdate, json: String) async throws {
        let transport = MockTransport([.json(Fixtures.issue())])
        let client = GitHubClient(token: nil, transport: transport)

        _ = try await client.updateIssue(owner: "octocat", repository: "Hello-World", number: 7, update)

        let request = try #require(await transport.requests.first)
        #expect(request.method == .patch)
        #expect(request.url.absoluteString == Self.root + "/issues/7")
        let expected = try #require(jsonObject(json))
        #expect(request.bodyObject == expected)
    }

    @Test("Closes and reopens an issue")
    func closeAndReopen() async throws {
        let transport = MockTransport([.json(Fixtures.issue(state: "closed")), .json(Fixtures.issue(state: "open"))])
        let client = GitHubClient(token: nil, transport: transport)

        let closed = try await client.updateIssue(
            owner: "octocat", repository: "Hello-World", number: 7, GitHubIssueUpdate(state: .closed)
        )
        let reopened = try await client.updateIssue(
            owner: "octocat", repository: "Hello-World", number: 7, GitHubIssueUpdate(state: .open)
        )

        #expect(closed.state == .closed)
        #expect(reopened.state == .open)
    }

    @Test("Creates an issue")
    func create() async throws {
        let json = Fixtures.issue(id: 9_010, number: 10, milestone: Fixtures.milestone(number: 4))
        let transport = MockTransport([.json(json, status: 201), .json(json, status: 201)])
        let client = GitHubClient(token: nil, transport: transport)

        let issue = try await client.createIssue(
            owner: "octocat", repository: "Hello-World", title: "Found a bug", body: "It fails.", milestone: 4
        )
        _ = try await client.createIssue(owner: "octocat", repository: "Hello-World", title: "Short")

        #expect(issue.id == 9_010)
        #expect(issue.number == 10)
        #expect(issue.milestone?.number == 4)
        let requests = await transport.requests
        #expect(requests.map(\.method) == [.post, .post])
        #expect(requests[0].url.absoluteString == Self.root + "/issues")
        #expect(requests.map(\.bodyObject) == [
            jsonObject(#"{"title":"Found a bug","body":"It fails.","milestone":4}"#), jsonObject(#"{"title":"Short"}"#),
        ])
    }

    @Test("Returns GitHub's resource when it ignored the milestone", arguments: [nil, "null"] as [String?])
    func ignoredMilestone(milestone: String?) async throws {
        let json = Fixtures.issue(milestone: milestone)
        let client = GitHubClient(token: nil, transport: MockTransport([.json(json, status: 201), .json(json)]))

        let created = try await client.createIssue(
            owner: "octocat", repository: "Hello-World", title: "Found a bug", milestone: 4
        )
        let updated = try await client.updateIssue(
            owner: "octocat", repository: "Hello-World", number: 7, GitHubIssueUpdate(milestone: .set(4))
        )

        #expect(created.milestone == nil)
        #expect(updated.milestone == nil)
    }

    @Test("Keeps the client's errors for writes")
    func writeErrors() async throws {
        let transport = MockTransport([
            .json(#"{"message":"Validation Failed"}"#, status: 422),
            .json(#"{"message":"No permission"}"#, status: 403),
            .json(#"{"message":"Not Found"}"#, status: 404),
            .json(#"{"message":"Slow down"}"#, status: 403, headers: ["Retry-After": "30"]),
        ])
        let client = GitHubClient(token: nil, transport: transport)

        await #expect(throws: GitHubError.validationFailed(message: "Validation Failed")) {
            _ = try await client.createIssue(owner: "octocat", repository: "Hello-World", title: "x", milestone: 99)
        }
        for expected in [
            GitHubError.forbidden(message: "No permission"), .notFound(message: "Not Found"),
            .rateLimited(rateLimit: nil, retryAfter: .seconds(30)),
        ] {
            await #expect(throws: expected) {
                _ = try await client.updateIssue(
                    owner: "octocat", repository: "Hello-World", number: 7, GitHubIssueUpdate(state: .closed)
                )
            }
        }
        #expect(await transport.requests.count == 4)
    }

    @Test("Sends an interrupted create once and throws the transport's error")
    func interruptedCreate() async throws {
        let transport = LostResponseTransport()
        let client = GitHubClient(token: nil, transport: transport)

        let error = await #expect(throws: URLError.self) {
            _ = try await client.createIssue(owner: "octocat", repository: "Hello-World", title: "x")
        }

        #expect(error?.code == .networkConnectionLost)
        #expect(await transport.requests.count == 1)
    }

    @Test("Passes cancellation through")
    func cancelledCreate() async throws {
        let transport = LostResponseTransport(CancellationError())
        let client = GitHubClient(token: nil, transport: transport)

        await #expect(throws: CancellationError.self) {
            _ = try await client.createIssue(owner: "octocat", repository: "Hello-World", title: "x")
        }
        #expect(await transport.requests.count == 1)
    }

    @Test("Sends nothing if the task is already cancelled")
    func cancelledBeforeCreate() async throws {
        let transport = MockTransport([.json(Fixtures.issue(), status: 201)])
        let client = GitHubClient(token: nil, transport: transport)

        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await client.createIssue(owner: "octocat", repository: "Hello-World", title: "x")
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(await transport.requests.isEmpty)
    }
}
