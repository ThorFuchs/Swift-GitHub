// SPDX-License-Identifier: Apache-2.0
import Foundation
import GitHubAPI

/// Plays GitHub for one synthetic issue, without a network or a token.
actor ScriptedGitHub: HTTPTransport {
    /// What happens to the next comment that is posted.
    enum Delivery {
        /// GitHub creates it, but the answer is lost.
        case answerLost
        /// The connection fails before GitHub gets the request.
        case requestLost
        /// The request is lost, and another program with the same account posts the same visible text.
        case requestLostAndCopied
    }

    struct Comment {
        var id: Int
        var login: String?
        var body: String
    }

    static let root = "https://api.github.com/repos/octocat/Hello-World"
    static let accounts = ["octocat": 1, "hubot": 2]

    private var comments = [
        Comment(id: 5_001, login: "hubot", body: "Is this still open?"),
        Comment(id: 5_002, login: nil, body: "Yes."),
        Comment(id: 5_003, login: "octocat", body: "I'll take it."),
    ]
    private var delivery = Delivery.answerLost
    private(set) var posts = 0

    func setDelivery(_ delivery: Delivery) {
        self.delivery = delivery
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        switch (request.method, request.url.path) {
        case (.get, "/user"):
            return try json(["id": 1, "login": "octocat"])
        case (.get, "/repos/octocat/Hello-World/issues/7/comments"):
            return try page(of: request.url)
        case (.post, "/repos/octocat/Hello-World/issues/7/comments"):
            posts += 1
            let fields = try JSONSerialization.jsonObject(with: request.body ?? Data()) as? [String: Any]
            let text = fields?["body"] as? String ?? ""
            let id = (comments.map(\.id).max() ?? 5_000) + 1
            switch delivery {
            case .answerLost:
                comments.append(Comment(id: id, login: "octocat", body: text))
            case .requestLost:
                break
            case .requestLostAndCopied:
                let visible = text.components(separatedBy: "\n\n<!--")[0]
                comments.append(Comment(id: id, login: "octocat", body: visible))
            }
            throw URLError(.networkConnectionLost)
        case (.get, let path) where path.hasPrefix("/repos/octocat/Hello-World/issues/comments/"):
            guard let comment = comments.first(where: { String($0.id) == request.url.lastPathComponent }) else {
                return try json(["message": "Not Found"], status: 404)
            }
            return try json(object(comment))
        default:
            return try json(["message": "Not Found"], status: 404)
        }
    }

    /// Two comments per page. Every page repeats the last comment of the page
    /// before, as happens when the list changes while it's read.
    private func page(of url: URL) throws -> HTTPResponse {
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let number = query.first { $0.name == "page" }?.value.flatMap { Int($0) } ?? 1
        let items = comments.dropFirst(number - 1).prefix(2)
        let hasNext = comments.count > number + 1
        let link = "<\(Self.root)/issues/7/comments?per_page=100&page=\(number + 1)>; rel=\"next\""
        return try json(items.map(object), headers: hasNext ? ["Link": link] : [:])
    }

    private func object(_ comment: Comment) -> [String: Any] {
        let user: Any = comment.login.map { ["id": Self.accounts[$0] ?? 0, "login": $0] as [String: Any] } ?? NSNull()
        return [
            "id": comment.id, "user": user, "body": comment.body,
            "issue_url": Self.root + "/issues/7",
            "html_url": "https://github.com/octocat/Hello-World/issues/7#issuecomment-\(comment.id)",
            "created_at": "2026-12-13T16:53:34Z", "updated_at": "2026-12-13T16:53:34Z",
        ]
    }

    private func json(_ value: Any, status: Int = 200, headers: [String: String] = [:]) throws -> HTTPResponse {
        HTTPResponse(statusCode: status, headers: headers, body: try JSONSerialization.data(withJSONObject: value))
    }
}
