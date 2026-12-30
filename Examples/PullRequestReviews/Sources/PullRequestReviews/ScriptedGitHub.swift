// SPDX-License-Identifier: Apache-2.0
import Foundation
import GitHubAPI

/// Plays GitHub for one synthetic pull request, without a network or a token.
actor ScriptedGitHub: HTTPTransport {
    /// What happens while the reviews are read.
    enum Event {
        case nothing
        case baseMoves
        case headIsReplaced
        case forkIsDeleted
        case secondPageIsRefused
        case secondPageIsThrottled
    }

    static let root = "https://api.github.com/repos/octocat/Hello-World"
    static let oldHead = String(repeating: "a", count: 40)
    static let head = String(repeating: "b", count: 40)
    static let newHead = String(repeating: "e", count: 40)
    static let base = String(repeating: "c", count: 40)
    static let newBase = String(repeating: "d", count: 40)

    private let event: Event
    private var headSHA = ScriptedGitHub.head
    private var baseSHA = ScriptedGitHub.base
    private var forkExists = true
    private(set) var posts = 0

    init(_ event: Event) {
        self.event = event
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let query = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let isSecondPage = query.contains { $0.name == "page" && $0.value == "2" }
        switch (request.method, request.url.path) {
        case (.get, "/repos/octocat/Hello-World/pulls/8"):
            return try json(pullRequest)
        case (.get, "/repos/octocat/Hello-World/pulls/8/reviews") where !isSecondPage:
            // A short page with a next one.
            let link = "<\(Self.root)/pulls/8/reviews?per_page=100&page=2>; rel=\"next\""
            return try json([
                review(80, "octocat", 1, "APPROVED", Self.oldHead),
                review(81, "hubot", 2, "DISMISSED", Self.head),
            ], headers: ["Link": link])
        case (.get, "/repos/octocat/Hello-World/pulls/8/reviews"):
            switch event {
            case .nothing: break
            case .baseMoves: baseSHA = Self.newBase
            case .headIsReplaced: headSHA = Self.newHead
            case .forkIsDeleted: forkExists = false
            case .secondPageIsRefused: return try json(["message": "No access"], status: 403)
            case .secondPageIsThrottled: return try json([:] as [String: Any], status: 429, headers: ["Retry-After": "30"])
            }
            return try json([
                review(82, "octocat", 1, "CHANGES_REQUESTED", Self.head),
                review(83, nil, 0, "COMMENTED", Self.head),
            ])
        case (.post, "/repos/octocat/Hello-World/pulls/8/reviews"):
            posts += 1
            let fields = try JSONSerialization.jsonObject(with: request.body ?? Data()) as? [String: Any]
            return try json(review(84, "octocat", 1, "COMMENTED", fields?["commit_id"] as? String ?? headSHA))
        default:
            return try json(["message": "Not Found"], status: 404)
        }
    }

    private var pullRequest: [String: Any] {
        let fork: Any = forkExists ? ["id": 2_002, "full_name": "hubot/Hello-World"] as [String: Any] : NSNull()
        return [
            "id": 9_008, "number": 8, "title": "Change", "state": "open", "draft": false,
            "head": ["ref": "main", "sha": headSHA, "repo": fork] as [String: Any],
            "base": [
                "ref": "main", "sha": baseSHA, "repo": ["id": 1_001, "full_name": "octocat/Hello-World"] as [String: Any],
            ] as [String: Any],
        ]
    }

    private func review(_ id: Int, _ login: String?, _ user: Int, _ state: String, _ commit: String) -> [String: Any] {
        let author: Any = login.map { ["id": user, "login": $0] as [String: Any] } ?? NSNull()
        return [
            "id": id, "user": author, "body": "", "state": state, "commit_id": commit,
            "submitted_at": "2026-12-13T16:53:34Z",
        ]
    }

    private func json(_ value: Any, status: Int = 200, headers: [String: String] = [:]) throws -> HTTPResponse {
        HTTPResponse(statusCode: status, headers: headers, body: try JSONSerialization.data(withJSONObject: value))
    }
}
