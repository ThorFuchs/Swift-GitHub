// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import GitHubAPI

private let root = "https://api.github.com/repos/octocat/Hello-World"
private let firstHead = String(repeating: "a", count: 40)
private let secondHead = String(repeating: "b", count: 40)
private let firstBase = String(repeating: "c", count: 40)
private let secondBase = String(repeating: "d", count: 40)

@Suite("Pull request endpoints")
struct PullRequestEndpointTests {
    static func pullRequest(
        head: String = firstHead, base: String = firstBase,
        headRepository: String = #"{"id":2002,"full_name":"hubot/Hello-World","fork":true}"#,
        state: String = "open", draft: Bool = false, mergedAt: String = "null"
    ) -> String {
        #"""
        {"id":9008,"number":8,"title":"Change","state":"\#(state)","draft":\#(draft),"merged_at":\#(mergedAt),
         "html_url":"https://github.com/octocat/Hello-World/pull/8",
         "head":{"label":"hubot:main","ref":"main","sha":"\#(head)","repo":\#(headRepository)},
         "base":{"label":"octocat:main","ref":"main","sha":"\#(base)",
                 "repo":{"id":1001,"full_name":"octocat/Hello-World","fork":false}}}
        """#
    }

    func read(_ responses: [String]) async throws -> [GitHubPullRequest] {
        let client = GitHubClient(token: nil, transport: MockTransport(responses.map { .json($0) }))
        var result: [GitHubPullRequest] = []
        for _ in responses {
            result.append(try await client.pullRequest(owner: "octocat", repository: "Hello-World", number: 8))
        }
        return result
    }

    @Test("Reads commit, branch and repository of both sides")
    func bothSides() async throws {
        let pull = try #require(try await read([Self.pullRequest()]).first)

        #expect(pull.head == GitHubPullRequestEndpoint(
            branch: "main", sha: firstHead,
            repository: GitHubRepositoryReference(id: 2_002, fullName: "hubot/Hello-World")
        ))
        #expect(pull.base == GitHubPullRequestEndpoint(
            branch: "main", sha: firstBase,
            repository: GitHubRepositoryReference(id: 1_001, fullName: "octocat/Hello-World")
        ))
        #expect(pull.baseSHA == firstBase)
        // Both branches have the same name; only the repositories differ.
        #expect(pull.headBranch == pull.baseBranch)
        #expect(pull.head?.repository?.id != pull.base?.repository?.id)
    }

    @Test("Reports no repository for a deleted fork", arguments: [
        pullRequest(headRepository: "null"),
        pullRequest().replacingOccurrences(of: #","repo":{"id":2002,"full_name":"hubot/Hello-World","fork":true}"#, with: ""),
    ])
    func deletedFork(json: String) async throws {
        let pull = try #require(try await read([json]).first)
        #expect(pull.head?.repository == nil)
        #expect(pull.headBranch == "main")
        #expect(pull.headSHA == firstHead)
        #expect(pull.base?.repository?.id == 1_001)
    }

    @Test("Shows a moved base with the same head")
    func movedBase() async throws {
        let pulls = try await read([Self.pullRequest(), Self.pullRequest(base: secondBase)])
        #expect(pulls[0].head == pulls[1].head)
        #expect(pulls[0].base != pulls[1].base)
        #expect(pulls.map(\.baseSHA) == [firstBase, secondBase])
    }

    @Test("Shows a replaced head with the same base")
    func replacedHead() async throws {
        let pulls = try await read([Self.pullRequest(), Self.pullRequest(head: secondHead)])
        #expect(pulls[0].base == pulls[1].base)
        #expect(pulls.map(\.headSHA) == [firstHead, secondHead])
    }

    @Test("Tells open, draft, closed and merged apart")
    func states() async throws {
        let pulls = try await read([
            Self.pullRequest(), Self.pullRequest(draft: true), Self.pullRequest(state: "closed"),
            Self.pullRequest(state: "closed", mergedAt: #""2026-12-24T14:59:03Z""#),
        ])
        #expect(pulls.map(\.state) == ["open", "open", "closed", "closed"])
        #expect(pulls.map(\.isDraft) == [false, true, false, false])
        #expect(pulls.map { $0.mergedAt != nil } == [false, false, false, true])
    }

    @Test("Reads a pull request without its sides")
    func missingSides() async throws {
        let pulls = try await read([
            #"{"id":1,"number":8,"title":"x"}"#, #"{"id":1,"number":8,"title":"x","head":null,"base":{}}"#,
        ])
        #expect(pulls.map(\.head) == [nil, nil])
        #expect(pulls.map(\.base) == [nil, GitHubPullRequestEndpoint()])
        #expect(pulls.map(\.baseSHA) == [nil, nil])
    }

    @Test("Keeps the initializer and the settable properties")
    func compatibility() {
        var pull = GitHubPullRequest(id: 1, number: 8, title: "x")
        #expect(pull.head == nil && pull.base == nil)
        pull.headBranch = nil
        #expect(pull.head == nil)

        pull.headBranch = "feature/x"
        pull.headSHA = firstHead
        pull.baseBranch = "main"
        pull.baseSHA = firstBase

        #expect(pull.head == GitHubPullRequestEndpoint(branch: "feature/x", sha: firstHead))
        #expect(pull.base == GitHubPullRequestEndpoint(branch: "main", sha: firstBase))
        pull.head?.repository = GitHubRepositoryReference(id: 2_002, fullName: "hubot/Hello-World")
        pull.headSHA = secondHead
        #expect(pull.head?.repository?.id == 2_002)
        #expect(pull.headSHA == secondHead)
    }
}

@Suite("Pull request reviews")
struct PullRequestReviewTests {
    static func review(
        id: Int = 80, user: String? = #"{"login":"octocat","id":1}"#, body: String? = #""Looks good""#,
        state: String = "APPROVED", commit: String? = "\"\(firstHead)\"",
        submittedAt: String? = #""2026-12-13T16:53:34Z""#
    ) -> String {
        let optional = [("user", user), ("body", body), ("commit_id", commit), ("submitted_at", submittedAt)]
            .compactMap { key, value in value.map { "\"\(key)\":\($0)," } }.joined()
        return #"""
        {"id":\#(id),"node_id":"MDE3OlB1bGxSZXF1ZXN0UmV2aWV3ODA=",\#(optional)"state":"\#(state)",
         "html_url":"https://github.com/octocat/Hello-World/pull/8#pullrequestreview-\#(id)",
         "pull_request_url":"\#(root)/pulls/8","author_association":"MEMBER"}
        """#
    }

    static func next(_ page: Int) -> [String: String] {
        ["Link": "<\(root)/pulls/8/reviews?per_page=100&page=\(page)>; rel=\"next\""]
    }

    func list(_ client: GitHubClient) async throws -> GitHubPage<GitHubPullRequestReview> {
        try await client.pullRequestReviews(owner: "octocat", repository: "Hello-World", number: 8)
    }

    func create(
        _ client: GitHubClient, commitSHA: String = firstHead, event: GitHubReviewEvent = .approve, body: String? = nil
    ) async throws -> GitHubPullRequestReview {
        try await client.createPullRequestReview(
            owner: "octocat", repository: "Hello-World", number: 8, commitSHA: commitSHA, event: event, body: body
        )
    }

    // MARK: - Reading

    @Test("Reads identity, author, text, state, commit and time")
    func fields() async throws {
        let transport = MockTransport([.json("[\(Self.review())]")])
        let page = try await list(GitHubClient(token: nil, transport: transport))

        #expect(page.items == [GitHubPullRequestReview(
            id: 80, author: GitHubUser(id: 1, login: "octocat"), body: "Looks good", state: .approved,
            commitSHA: firstHead, submittedAt: Date(timeIntervalSince1970: 1_797_180_814),
            htmlURL: URL(string: "https://github.com/octocat/Hello-World/pull/8#pullrequestreview-80")
        )])
        #expect(await transport.requests.first?.method == .get)
        #expect(await transport.requests.first?.url.absoluteString == root + "/pulls/8/reviews?per_page=100")
    }

    @Test("Reads every state and keeps unknown ones", arguments: [
        ("APPROVED", .approved), ("CHANGES_REQUESTED", .changesRequested), ("COMMENTED", .commented),
        ("DISMISSED", .dismissed), ("PENDING", .pending), ("ESCALATED", .unknown("ESCALATED")),
    ] as [(String, GitHubReviewState)])
    func states(name: String, expected: GitHubReviewState) async throws {
        let transport = MockTransport([.json("[\(Self.review(state: name))]")])
        #expect(try await list(GitHubClient(token: nil, transport: transport)).items.map(\.state) == [expected])
    }

    @Test("Accepts missing data without filling it in", arguments: [nil, "null"] as [String?])
    func missingData(value: String?) async throws {
        let json = Self.review(user: value, body: value, state: "PENDING", commit: value, submittedAt: value)
        let transport = MockTransport([.json("[\(json),\(Self.review(id: 81, body: #""""#))]")])
        let reviews = try await list(GitHubClient(token: nil, transport: transport)).items

        #expect(reviews[0].author == nil)
        #expect(reviews[0].commitSHA == nil)
        #expect(reviews[0].submittedAt == nil)
        #expect(reviews.map(\.body) == [nil, ""])
    }

    @Test("Rejects a review without its ID or state", arguments: ["id", "state"])
    func malformed(key: String) async throws {
        let json = Self.review().replacingOccurrences(of: "\"\(key)\":", with: "\"other\":")
        let client = GitHubClient(token: nil, transport: MockTransport([.json("[\(json)]")]))
        await #expect(throws: GitHubError.self) { _ = try await list(client) }
    }

    @Test("Keeps outdated, dismissed and repeated reviews over short pages")
    func history() async throws {
        let transport = MockTransport([
            .json("[\(Self.review(id: 80))]", headers: Self.next(2)),
            .json("[]", headers: Self.next(3)),
            .json("""
            [\(Self.review(id: 81, state: "DISMISSED")),
             \(Self.review(id: 82, state: "CHANGES_REQUESTED", commit: "\"\(secondHead)\""))]
            """),
        ])
        let client = GitHubClient(token: nil, transport: transport)

        let reviews = try await client.allItems(from: list(client))

        #expect(reviews.map(\.id) == [80, 81, 82])
        #expect(reviews.map(\.author?.id) == [1, 1, 1])
        #expect(reviews.map(\.state) == [.approved, .dismissed, .changesRequested])
        #expect(reviews.filter { $0.commitSHA == secondHead }.map(\.id) == [82])
        #expect(await transport.requests.count == 3)
    }

    @Test("Limits the page size and the number of items")
    func limits() async throws {
        let transport = MockTransport([
            .json("[\(Self.review(id: 80)),\(Self.review(id: 81))]", headers: Self.next(2)), .json("[]"),
        ])
        let client = GitHubClient(token: nil, transport: transport)
        let first = try await client.pullRequestReviews(
            owner: "octocat", repository: "Hello-World", number: 8, perPage: 500
        )
        #expect(try await client.allItems(from: first, limit: 1).map(\.id) == [80])
        _ = try await client.pullRequestReviews(owner: "octocat", repository: "Hello-World", number: 8, perPage: 0)
        #expect(await transport.requests.map(\.url.query) == ["per_page=100", "per_page=1"])
    }

    @Test("Never follows a next page to another origin")
    func foreignNextPage() async throws {
        let link = ["Link": "<https://example.com/reviews?page=2>; rel=\"next\""]
        let transport = MockTransport([.json("[\(Self.review())]", headers: link)])
        let client = GitHubClient(token: GitHubToken("synthetic"), transport: transport)
        let first = try await list(client)
        await #expect(throws: GitHubError.self) { _ = try await client.nextPage(after: first) }
        #expect(await transport.requests.count == 1)
    }

    @Test("Reports an incomplete list as an error")
    func laterPageFails() async throws {
        let transport = MockTransport([
            .json("[\(Self.review())]", headers: Self.next(2)), .json("{}", status: 429, headers: ["Retry-After": "30"]),
        ])
        let client = GitHubClient(token: nil, transport: transport)
        await #expect(throws: GitHubError.rateLimited(rateLimit: nil, retryAfter: .seconds(30))) {
            _ = try await client.allItems(from: list(client))
        }
    }

    @Test("Stops between pages when the task is cancelled")
    func cancelledBetweenPages() async throws {
        let transport = MockTransport([
            .json("[\(Self.review())]", headers: Self.next(2)), .json("[\(Self.review())]", headers: Self.next(3)),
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

    @Test("Looks a review up in its pull request")
    func lookup() async throws {
        let transport = MockTransport([.json(Self.review(id: 5_000_000_001, state: "DISMISSED"))])
        let review = try await GitHubClient(token: nil, transport: transport).pullRequestReview(
            owner: "octocat", repository: "Hello-World", number: 8, id: 5_000_000_001
        )
        #expect(review.id == 5_000_000_001)
        #expect(review.state == .dismissed)
        #expect(await transport.requests.first?.url.absoluteString == root + "/pulls/8/reviews/5000000001")
    }

    @Test("Keeps the client's errors for every operation and sends each request once", arguments: [
        (401, .unauthorized(message: "No")), (403, .forbidden(message: "No")), (404, .notFound(message: "No")),
        (422, .validationFailed(message: "No")), (429, .rateLimited(rateLimit: nil, retryAfter: nil)),
    ] as [(Int, GitHubError)])
    func refused(status: Int, expected: GitHubError) async throws {
        let response = HTTPResponse.json(#"{"message":"No"}"#, status: status)
        let transport = MockTransport([response, response, response])
        let client = GitHubClient(token: nil, transport: transport)
        await #expect(throws: expected) { _ = try await list(client) }
        await #expect(throws: expected) {
            _ = try await client.pullRequestReview(owner: "octocat", repository: "Hello-World", number: 8, id: 80)
        }
        await #expect(throws: expected) { _ = try await create(client) }
        #expect(await transport.requests.count == 3)
    }

    // MARK: - Writing

    @Test("Sends exactly the commit, event and text", arguments: [
        (.approve, nil, #"{"commit_id":"SHA","event":"APPROVE"}"#),
        (.approve, "Fine", #"{"commit_id":"SHA","event":"APPROVE","body":"Fine"}"#),
        (.requestChanges, "Add a test", #"{"commit_id":"SHA","event":"REQUEST_CHANGES","body":"Add a test"}"#),
        (.comment, " über\n🎉", #"{"commit_id":"SHA","event":"COMMENT","body":" über\n🎉"}"#),
    ] as [(GitHubReviewEvent, String?, String)])
    func createReview(event: GitHubReviewEvent, body: String?, json: String) async throws {
        let transport = MockTransport([.json(Self.review())])
        let review = try await create(GitHubClient(token: nil, transport: transport), event: event, body: body)

        #expect(review.commitSHA == firstHead)
        let request = try #require(await transport.requests.first)
        #expect(request.method == .post)
        #expect(request.url.absoluteString == root + "/pulls/8/reviews")
        let expected = try #require(jsonObject(json.replacingOccurrences(of: "SHA", with: firstHead)))
        #expect(request.bodyObject == expected)
        #expect(await transport.requests.count == 1)
    }

    @Test("Sends nothing without a text that the event needs", arguments: [
        (.comment, nil), (.comment, ""), (.requestChanges, nil), (.requestChanges, " \n\t"),
    ] as [(GitHubReviewEvent, String?)])
    func missingBody(event: GitHubReviewEvent, body: String?) async throws {
        let transport = MockTransport([])
        await #expect(throws: GitHubReviewRequestError.missingBody(event)) {
            _ = try await create(GitHubClient(token: nil, transport: transport), event: event, body: body)
        }
        #expect(await transport.requests.isEmpty)
    }

    @Test("Sends nothing without a full commit SHA", arguments: ["", "abc1234", "main", String(repeating: "g", count: 40)])
    func invalidCommit(sha: String) async throws {
        let transport = MockTransport([])
        await #expect(throws: GitHubReviewRequestError.invalidCommitSHA(sha)) {
            _ = try await create(GitHubClient(token: nil, transport: transport), commitSHA: sha)
        }
        #expect(await transport.requests.isEmpty)
    }

    @Test("Shows the commit GitHub stored, even if it's another one")
    func otherCommit() async throws {
        let transport = MockTransport([.json(Self.review(commit: "\"\(secondHead)\""))])
        #expect(try await create(GitHubClient(token: nil, transport: transport)).commitSHA == secondHead)
    }

    @Test("Sends an interrupted review once and throws the transport's error")
    func interruptedCreate() async throws {
        let transport = LostResponseTransport()
        let error = await #expect(throws: URLError.self) {
            _ = try await create(GitHubClient(token: nil, transport: transport))
        }
        #expect(error?.code == .networkConnectionLost)
        #expect(await transport.requests.count == 1)
    }

    @Test("Sends a review with an unclear answer once", arguments: [
        HTTPResponse.json("{}", status: 502), .json("<html>"), .json("{}"),
    ])
    func unclearCreate(response: HTTPResponse) async throws {
        let transport = MockTransport([response])
        await #expect(throws: GitHubError.self) {
            _ = try await create(GitHubClient(token: nil, transport: transport))
        }
        #expect(await transport.requests.count == 1)
    }

    @Test("Passes cancellation of a review through")
    func cancelledCreate() async throws {
        let transport = LostResponseTransport(CancellationError())
        await #expect(throws: CancellationError.self) {
            _ = try await create(GitHubClient(token: nil, transport: transport))
        }
        #expect(await transport.requests.count == 1)
    }

    @Test("Sends nothing if the task is already cancelled")
    func cancelledBeforeCreate() async throws {
        let transport = MockTransport([.json(Self.review())])
        let client = GitHubClient(token: nil, transport: transport)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await create(client)
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(await transport.requests.isEmpty)
    }
}
