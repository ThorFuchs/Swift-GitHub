// SPDX-License-Identifier: Apache-2.0
import Foundation
import GitHubAPI

/// Plays GitHub for one synthetic branch, without a network or a token.
actor ScriptedGitHub: HTTPTransport {
    struct Commit {
        var parent: String?
        var files: [String: Data]
    }

    private var head: String
    private var commits: [String: Commit]
    private var losesAnswers = false
    private var nextPush: [String: Data]?
    private(set) var writes = 0

    init(files: [String: Data]) {
        head = Self.sha(1)
        commits = [head: Commit(parent: nil, files: files)]
    }

    func loseAnswers() { losesAnswers = true }

    /// Someone else's commit right after the next file is read.
    func pushAfterNextFile(_ files: [String: Data]) { nextPush = files }

    /// Someone else's commit now.
    func push(_ files: [String: Data]) {
        let sha = Self.sha(commits.count + 1)
        commits[sha] = Commit(parent: head, files: commits[head]!.files.merging(files) { $1 })
        head = sha
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let root = "/repos/octocat/Hello-World/"
        let path = request.url.path
        switch request.method {
        case .post where path == "/graphql":
            writes += 1
            let answer = try commit(request.body ?? Data())
            if losesAnswers { throw URLError(.networkConnectionLost) }
            return answer
        case .get where path == root + "git/ref/heads/main":
            return try json(["ref": "refs/heads/main", "object": ["sha": head]])
        case .get where path.hasPrefix(root + "git/commits/"):
            let sha = request.url.lastPathComponent
            guard let commit = commits[sha] else { break }
            return try json([
                "sha": sha, "tree": ["sha": Self.sha(0)], "message": "",
                "parents": commit.parent.map { [["sha": $0]] } ?? [],
            ])
        case .get where path.hasPrefix(root + "contents/"):
            let query = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems
            let ref = query?.first { $0.name == "ref" }?.value ?? "main"
            let name = request.url.lastPathComponent
            guard let content = commits[ref == "main" ? head : ref]?.files[name] else { break }
            if let files = nextPush {
                nextPush = nil
                push(files)
            }
            return try json([
                "type": "file", "name": name, "path": name, "sha": Self.sha(0), "size": content.count,
                "encoding": "base64", "content": content.base64EncodedString(),
            ])
        default: break
        }
        return try json(["message": "Not Found"], status: 404)
    }

    private func commit(_ body: Data) throws -> HTTPResponse {
        let object = try JSONSerialization.jsonObject(with: body) as? [String: Any]
        let input = (object?["variables"] as? [String: Any])?["input"] as? [String: Any]
        guard input?["expectedHeadOid"] as? String == head else {
            return try json([
                "data": ["createCommitOnBranch": NSNull()],
                "errors": [["type": "STALE_DATA", "message": "The branch moved"]],
            ])
        }
        let additions = (input?["fileChanges"] as? [String: Any])?["additions"] as? [[String: String]] ?? []
        var files: [String: Data] = [:]
        for addition in additions {
            files[addition["path"] ?? ""] = Data(base64Encoded: addition["contents"] ?? "")
        }
        push(files)
        return try json(["data": ["createCommitOnBranch": ["commit": ["oid": head], "ref": ["name": "main"]]]])
    }

    private func json(_ value: Any, status: Int = 200) throws -> HTTPResponse {
        HTTPResponse(statusCode: status, headers: [:], body: try JSONSerialization.data(withJSONObject: value))
    }

    private static func sha(_ number: Int) -> String {
        let digits = String(number, radix: 16)
        return String(repeating: "0", count: 40 - digits.count) + digits
    }
}
