// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import GitHubAPI

@Suite("Pull requests")
struct PullRequestTests {
    static let root = "https://api.github.com/repos/octocat/Hello-World"

    func json(number: Int, merged: String = "null") -> String {
        """
        {"id": 90\(number), "number": \(number), "title": "Change", "draft": false,
         "state": "\(merged == "null" ? "open" : "closed")", "merged_at": \(merged),
         "html_url": "https://github.com/octocat/Hello-World/pull/\(number)",
         "head": {"ref": "feature/x", "sha": "abc"}, "base": {"ref": "main", "sha": "def"}}
        """
    }

    @Test("Lists pull requests with their branches, commit and merge date")
    func list() async throws {
        let transport = MockTransport([.json("[\(json(number: 8)),\(json(number: 7, merged: "\"2026-12-24T14:59:03Z\""))]")])
        let client = GitHubClient(token: nil, transport: transport)

        let page = try await client.pullRequests(owner: "octocat", repository: "Hello-World", state: .all, perPage: 500)

        #expect(page.items.map(\.number) == [8, 7])
        #expect(page.items.map(\.state) == ["open", "closed"])
        #expect(page.items[0].headBranch == "feature/x")
        #expect(page.items[0].headSHA == "abc")
        #expect(page.items[0].baseBranch == "main")
        #expect(page.items[0].mergedAt == nil)
        #expect(page.items[1].mergedAt == Date(timeIntervalSince1970: 1_798_124_343))
        #expect(await transport.requests.first?.url.absoluteString == Self.root + "/pulls?state=all&per_page=100")
    }

    @Test("Always sends a branch filter with its owner", arguments: [
        ("feature/x", "octocat:feature/x"), ("fork:feature/x", "fork:feature/x"),
    ])
    func filter(head: String, sent: String) async throws {
        let transport = MockTransport([.json("[]")])
        let client = GitHubClient(token: nil, transport: transport)

        _ = try await client.pullRequests(
            owner: "octocat", repository: "Hello-World", state: .open, head: head, base: "main"
        )

        let url = try #require(await transport.requests.first?.url)
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(items.first { $0.name == "head" }?.value == sent)
        #expect(items.first { $0.name == "base" }?.value == "main")
        #expect(items.first { $0.name == "state" }?.value == "open")
    }

    @Test("Returns one pull request by number")
    func lookup() async throws {
        let transport = MockTransport([.json(json(number: 8)), .json(#"{"message": "Not Found"}"#, status: 404)])
        let client = GitHubClient(token: nil, transport: transport)

        #expect(try await client.pullRequest(owner: "octocat", repository: "Hello-World", number: 8).number == 8)
        #expect(await transport.requests.first?.url.absoluteString == Self.root + "/pulls/8")
        await #expect(throws: GitHubError.notFound(message: "Not Found")) {
            _ = try await client.pullRequest(owner: "octocat", repository: "Hello-World", number: 9)
        }
    }
}
