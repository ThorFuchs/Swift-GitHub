// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import GitHubAPI

@Suite("Milestones")
struct MilestoneTests {
    static let root = "https://api.github.com/repos/octocat/Hello-World"

    @Test("Reads milestones across pages")
    func pages() async throws {
        let next = Self.root + "/milestones?state=all&per_page=1&page=2"
        let transport = MockTransport([
            .json("[\(Fixtures.milestone(id: 501, number: 1, dueOn: #""2027-01-31T08:00:00Z""#))]",
                  headers: ["Link": "<\(next)>; rel=\"next\""]),
            .json("[\(Fixtures.milestone(id: 502, number: 2, description: "null", state: "closed", closedAt: #""2026-12-14T09:10:11Z""#))]"),
        ])
        let client = GitHubClient(token: nil, transport: transport)

        let first = try await client.milestones(owner: "octocat", repository: "Hello-World", state: .all, perPage: 1)
        let all = try await client.allItems(from: first)

        #expect(all.map(\.id) == [501, 502])
        #expect(all.map(\.number) == [1, 2])
        #expect(all.map(\.state) == [.open, .closed])
        #expect(all.map(\.description) == ["Tracking", nil])
        #expect(all.map(\.dueOn) == [Date(timeIntervalSince1970: 1_801_382_400), nil])
        #expect(all.map(\.closedAt) == [nil, Date(timeIntervalSince1970: 1_797_239_411)])
        #expect(all[0].updatedAt == Date(timeIntervalSince1970: 1_797_239_411))
        #expect(all[0].openIssueCount == 4)
        #expect(all[0].closedIssueCount == 8)
        #expect(all[0].htmlURL.absoluteString == "https://github.com/octocat/Hello-World/milestone/1")
        #expect(await transport.requests.map(\.url.absoluteString) == [Self.root + "/milestones?state=all&per_page=1", next])
    }

    @Test("Reads an empty page")
    func emptyPage() async throws {
        let transport = MockTransport([.json("[]")])
        let client = GitHubClient(token: nil, transport: transport)

        let page = try await client.milestones(owner: "octocat", repository: "Hello-World", state: .closed, perPage: 500)

        #expect(page.items.isEmpty)
        #expect(!page.hasNextPage)
        #expect(await transport.requests.first?.url.query == "state=closed&per_page=100")
    }

    @Test("Looks up a milestone by number, with the reference issues use")
    func lookup() async throws {
        let json = Fixtures.milestone(id: 1_002_604, number: 4, dueOn: #""2027-01-31T10:00:00+02:00""#)
        let transport = MockTransport([.json(json), .json(Fixtures.issue(milestone: json))])
        let client = GitHubClient(token: nil, transport: transport)

        let milestone = try await client.milestone(owner: "octocat", repository: "Hello-World", number: 4)
        let issue = try await client.issue(owner: "octocat", repository: "Hello-World", number: 7)

        #expect(milestone.id != Int64(milestone.number))
        #expect(milestone.dueOn == Date(timeIntervalSince1970: 1_801_382_400))
        #expect(issue.milestone == milestone.reference)
        #expect(await transport.requests.first?.url.absoluteString == Self.root + "/milestones/4")
    }

    @Test("Reports a missing milestone")
    func missing() async throws {
        let client = GitHubClient(token: nil, transport: MockTransport([.json(#"{"message":"Not Found"}"#, status: 404)]))
        await #expect(throws: GitHubError.notFound(message: "Not Found")) {
            _ = try await client.milestone(owner: "octocat", repository: "Hello-World", number: 99)
        }
    }
}
