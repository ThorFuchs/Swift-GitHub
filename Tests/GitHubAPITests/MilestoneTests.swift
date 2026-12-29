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

    // MARK: - Writing

    @Test("Creates a milestone with a UTC due date")
    func create() async throws {
        let transport = MockTransport([
            .json(Fixtures.milestone(id: 77, number: 5), status: 201), .json(Fixtures.milestone(), status: 201),
        ])
        let client = GitHubClient(token: nil, transport: transport)
        // 10:00 in a UTC+2 zone.
        let dueOn = try Date.ISO8601FormatStyle().parse("2027-01-31T10:00:00+02:00")

        let milestone = try await client.createMilestone(
            owner: "octocat", repository: "Hello-World", title: "v1.0", description: "Tracking", dueOn: dueOn
        )
        _ = try await client.createMilestone(owner: "octocat", repository: "Hello-World", title: "Short")

        #expect(milestone.id == 77)
        #expect(milestone.number == 5)
        let requests = await transport.requests
        #expect(requests.map(\.method) == [.post, .post])
        #expect(requests[0].url.absoluteString == Self.root + "/milestones")
        #expect(requests.map(\.bodyObject) == [
            jsonObject(#"{"title":"v1.0","description":"Tracking","due_on":"2027-01-31T08:00:00Z"}"#), jsonObject(#"{"title":"Short"}"#),
        ])
    }

    static let updates: [(GitHubMilestoneUpdate, String)] = [
        (GitHubMilestoneUpdate(state: .closed), #"{"state":"closed"}"#),
        (GitHubMilestoneUpdate(state: .open), #"{"state":"open"}"#),
        (GitHubMilestoneUpdate(dueOn: Date(timeIntervalSince1970: 1_801_382_400.75)), #"{"due_on":"2027-01-31T08:00:00Z"}"#),
        (GitHubMilestoneUpdate(dueOn: Date(timeIntervalSince1970: 1_800_014_400)), #"{"due_on":"2027-01-15T12:00:00Z"}"#),
        (GitHubMilestoneUpdate(title: "v2"), #"{"title":"v2"}"#),
        (GitHubMilestoneUpdate(description: ""), #"{"description":""}"#),
    ]

    @Test("Sends only the changed fields", arguments: updates)
    func sparseUpdate(update: GitHubMilestoneUpdate, json: String) async throws {
        let transport = MockTransport([.json(Fixtures.milestone())])
        let client = GitHubClient(token: nil, transport: transport)

        _ = try await client.updateMilestone(owner: "octocat", repository: "Hello-World", number: 4, update)

        let request = try #require(await transport.requests.first)
        #expect(request.method == .patch)
        #expect(request.url.absoluteString == Self.root + "/milestones/4")
        let expected = try #require(jsonObject(json))
        #expect(request.bodyObject == expected)
    }

    @Test("Uses a created milestone's number on an issue")
    func assignToIssue() async throws {
        let json = Fixtures.milestone(id: 77, number: 5)
        let transport = MockTransport([.json(json, status: 201), .json(Fixtures.issue(milestone: json))])
        let client = GitHubClient(token: nil, transport: transport)

        let milestone = try await client.createMilestone(owner: "octocat", repository: "Hello-World", title: "v1.0")
        let issue = try await client.updateIssue(
            owner: "octocat", repository: "Hello-World", number: 7,
            GitHubIssueUpdate(milestone: .set(milestone.number))
        )

        #expect(issue.milestone == milestone.reference)
        #expect(await transport.requests.last?.bodyObject == jsonObject(#"{"milestone":5}"#))
    }

    @Test("Keeps the client's errors for updates", arguments: [
        (403, [:], GitHubError.forbidden(message: "No")), (404, [:], .notFound(message: "No")),
        (422, [:], .validationFailed(message: "No")),
        (429, ["Retry-After": "60"], .rateLimited(rateLimit: nil, retryAfter: .seconds(60))),
    ] as [(Int, [String: String], GitHubError)])
    func updateErrors(status: Int, headers: [String: String], expected: GitHubError) async throws {
        let transport = MockTransport([.json(#"{"message":"No"}"#, status: status, headers: headers)])
        await #expect(throws: expected) {
            _ = try await GitHubClient(token: nil, transport: transport).updateMilestone(
                owner: "octocat", repository: "Hello-World", number: 4, GitHubMilestoneUpdate(state: .closed)
            )
        }
        #expect(await transport.requests.count == 1)
    }

    @Test("Reports validation errors and an interrupted create, each after one request")
    func failures() async throws {
        let rejecting = MockTransport([.json(#"{"message":"Validation Failed"}"#, status: 422)])
        await #expect(throws: GitHubError.validationFailed(message: "Validation Failed")) {
            _ = try await GitHubClient(token: nil, transport: rejecting)
                .createMilestone(owner: "octocat", repository: "Hello-World", title: "Taken")
        }
        #expect(await rejecting.requests.count == 1)

        let losing = LostResponseTransport()
        await #expect(throws: URLError.self) {
            _ = try await GitHubClient(token: nil, transport: losing)
                .createMilestone(owner: "octocat", repository: "Hello-World", title: "Lost")
        }
        #expect(await losing.requests.count == 1)
    }
}
