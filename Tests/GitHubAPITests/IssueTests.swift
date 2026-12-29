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
}
