// SPDX-License-Identifier: Apache-2.0
import Foundation
import GitHubAPI

/// An in-memory GitHub with the Git data endpoints that a workspace uses.
actor FakeGitHub: HTTPTransport {
    struct Item: Equatable {
        var mode: String
        var type: String
        var sha: String
    }

    struct Commit {
        var tree: String
        var parents: [String]
        var message: String
    }

    private(set) var blobs: [String: Data] = [:]
    private(set) var trees: [String: [String: Item]] = [:]
    private(set) var commits: [String: Commit] = [:]
    private(set) var refs: [String: String] = [:]
    private(set) var requests: [HTTPRequest] = []
    private(set) var pullRequests: [(title: String, head: String, base: String, body: String?, draft: Bool)] = []
    private var counter = 0
    private var interjection: (branch: String, files: [String: String?])?

    let owner = "octo"
    let repository = "notes"
    let defaultBranch = "main"

    init(files: [String: String], executables: Set<String> = []) async {
        let root = Self.emptyTreeSHA
        trees[root] = [:]
        var changes: [([String], String, String?)] = []
        for (path, text) in files {
            let sha = storeBlob(Data(text.utf8))
            changes.append((path.split(separator: "/").map(String.init), executables.contains(path) ? "100755" : "100644", sha))
        }
        let tree = apply(root, changes) ?? root
        let commit = newSHA()
        commits[commit] = Commit(tree: tree, parents: [], message: "Initial commit")
        refs[defaultBranch] = commit
    }

    static let emptyTreeSHA = "tree-empty"

    // MARK: - Test helpers

    /// Commits files as another user would; `nil` deletes a path.
    @discardableResult
    func push(_ files: [String: String?], to branch: String = "main", message: String = "Elsewhere") -> String {
        let head = refs[branch]!
        let changes = files.map { path, text in
            (path.split(separator: "/").map(String.init), "100644", text.map { storeBlob(Data($0.utf8)) })
        }
        let tree = apply(commits[head]!.tree, changes) ?? Self.emptyTreeSHA
        let commit = newSHA()
        commits[commit] = Commit(tree: tree, parents: [head], message: message)
        refs[branch] = commit
        return commit
    }

    /// Makes another user push just before the next branch update arrives.
    func interjectBeforeNextUpdate(_ files: [String: String?], on branch: String = "main") {
        interjection = (branch, files)
    }

    /// The files of a commit: path to text and mode.
    func files(at branch: String) -> [String: (text: String, mode: String)] {
        var result: [String: (text: String, mode: String)] = [:]
        func walk(_ tree: String, _ prefix: String) {
            for (name, item) in trees[tree] ?? [:] {
                let path = prefix.isEmpty ? name : prefix + "/" + name
                if item.type == "tree" {
                    walk(item.sha, path)
                } else {
                    result[path] = (String(decoding: blobs[item.sha]!, as: UTF8.self), item.mode)
                }
            }
        }
        walk(commits[refs[branch]!]!.tree, "")
        return result
    }

    /// The tree item at a path of a branch's commit.
    func item(_ path: String, at branch: String) -> Item? {
        var tree = commits[refs[branch]!]!.tree
        let components = path.split(separator: "/").map(String.init)
        for (index, name) in components.enumerated() {
            guard let item = trees[tree]?[name] else { return nil }
            if index == components.count - 1 { return item }
            tree = item.sha
        }
        return nil
    }

    func count(_ method: HTTPMethod, containing fragment: String) -> Int {
        requests.filter { $0.method == method && $0.url.path.contains(fragment) }.count
    }

    // MARK: - Transport

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        requests.append(request)
        let prefix = "/repos/\(owner)/\(repository)"
        let path = request.url.path
        guard path.hasPrefix(prefix) else { return Self.notFound }
        let route = String(path.dropFirst(prefix.count))
        let body = try request.body.map { try JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? nil

        switch (request.method, route) {
        case (.get, ""):
            return Self.json([
                "id": 1, "name": repository, "full_name": "\(owner)/\(repository)", "private": true,
                "owner": ["login": owner, "id": 2], "default_branch": defaultBranch,
            ])

        case (.get, let route) where route.hasPrefix("/git/ref/heads/"):
            let branch = String(route.dropFirst("/git/ref/heads/".count))
            guard let sha = refs[branch] else { return Self.notFound }
            return Self.reference(branch, sha)

        case (.get, let route) where route.hasPrefix("/git/commits/"):
            let sha = String(route.dropFirst("/git/commits/".count))
            guard let commit = commits[sha] else { return Self.notFound }
            return Self.commitJSON(sha, commit)

        case (.get, let route) where route.hasPrefix("/git/trees/"):
            let sha = String(route.dropFirst("/git/trees/".count))
            guard let items = trees[sha] else { return Self.notFound }
            let entries: [[String: Any]] = items.sorted { $0.key < $1.key }.map { name, item in
                var entry: [String: Any] = ["path": name, "mode": item.mode, "type": item.type, "sha": item.sha]
                if item.type == "blob" { entry["size"] = blobs[item.sha]?.count ?? 0 }
                return entry
            }
            return Self.json(["sha": sha, "truncated": false, "tree": entries])

        case (.get, let route) where route.hasPrefix("/git/blobs/"):
            let sha = String(route.dropFirst("/git/blobs/".count))
            guard let data = blobs[sha] else { return Self.notFound }
            return Self.json(["sha": sha, "size": data.count, "encoding": "base64", "content": data.base64EncodedString()])

        case (.post, "/git/blobs"):
            guard let text = body?["content"] as? String, let data = Data(base64Encoded: text) else { return Self.invalid }
            return Self.json(["sha": storeBlob(data)], status: 201)

        case (.post, "/git/trees"):
            guard let base = body?["base_tree"] as? String, trees[base] != nil,
                  let entries = body?["tree"] as? [[String: Any]] else { return Self.invalid }
            let changes = entries.map { entry in
                (
                    (entry["path"] as? String ?? "").split(separator: "/").map(String.init),
                    entry["mode"] as? String ?? "100644",
                    entry["sha"] as? String
                )
            }
            return Self.json(["sha": apply(base, changes) ?? Self.emptyTreeSHA], status: 201)

        case (.post, "/git/commits"):
            guard let message = body?["message"] as? String, let tree = body?["tree"] as? String,
                  let parents = body?["parents"] as? [String] else { return Self.invalid }
            let sha = newSHA()
            let commit = Commit(tree: tree, parents: parents, message: message)
            commits[sha] = commit
            return Self.commitJSON(sha, commit, status: 201)

        case (.patch, let route) where route.hasPrefix("/git/refs/heads/"):
            let branch = String(route.dropFirst("/git/refs/heads/".count))
            if let interjection, interjection.branch == branch {
                self.interjection = nil
                push(interjection.files, to: branch)
            }
            guard let current = refs[branch], let sha = body?["sha"] as? String, commits[sha] != nil else {
                return Self.notFound
            }
            guard descends(sha, from: current) else {
                return Self.json(["message": "Update is not a fast forward"], status: 422)
            }
            refs[branch] = sha
            return Self.reference(branch, sha)

        case (.post, "/git/refs"):
            guard let ref = body?["ref"] as? String, ref.hasPrefix("refs/heads/"),
                  let sha = body?["sha"] as? String else { return Self.invalid }
            let branch = String(ref.dropFirst("refs/heads/".count))
            guard refs[branch] == nil else { return Self.json(["message": "Reference already exists"], status: 422) }
            refs[branch] = sha
            return Self.reference(branch, sha, status: 201)

        case (.get, "/pulls"):
            let items = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let query = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
            let matches = pullRequests.indices.reversed().filter { index in
                let pull = pullRequests[index]
                // Like GitHub, ignore a head without an owner.
                let head = query["head"].flatMap { $0.contains(":") ? $0 : nil }
                return (head == nil || head == "\(owner):\(pull.head)")
                    && (query["base"] == nil || query["base"] == pull.base)
                    && (query["state"] == "all" || (query["state"] ?? "open") == (closed[index] == nil ? "open" : "closed"))
            }
            let data = try JSONSerialization.data(withJSONObject: matches.map(pullJSON))
            return HTTPResponse(statusCode: 200, headers: ["Content-Type": "application/json"], body: data)

        case (.post, "/pulls"):
            guard !refusesPullRequests, let title = body?["title"] as? String, let head = body?["head"] as? String,
                  let base = body?["base"] as? String else { return Self.invalid }
            let draft = body?["draft"] as? Bool ?? (body?["draft"] as? NSNumber)?.boolValue ?? false
            guard !pullRequests.indices.contains(where: {
                closed[$0] == nil && pullRequests[$0].head == head && pullRequests[$0].base == base
            }) else { return Self.json(["message": "A pull request already exists"], status: 422) }
            pullRequests.append((title, head, base, body?["body"] as? String, draft))
            return Self.json(pullJSON(pullRequests.count - 1), status: 201)

        default:
            return Self.notFound
        }
    }

    /// Closed pull requests by index, with their branch's commit then.
    private var closed: [Int: String] = [:]

    /// Closes the pull request with a number and keeps its commit.
    func closePullRequest(_ number: Int) {
        closed[number - 1] = refs[pullRequests[number - 1].head]!
    }

    /// Opens a pull request as another client would.
    func openPullRequest(head: String, base: String = "main") {
        pullRequests.append(("Elsewhere", head, base, nil, false))
    }

    private var refusesPullRequests = false

    /// Refuses every new pull request.
    func refusePullRequests() {
        refusesPullRequests = true
    }

    /// Creates or moves a branch.
    func setBranch(_ branch: String, to commit: String?) {
        refs[branch] = commit
    }

    private func pullJSON(_ index: Int) -> [String: Any] {
        let pull = pullRequests[index]
        return [
            "id": 100 + index, "number": index + 1, "title": pull.title,
            "state": closed[index] == nil ? "open" : "closed", "draft": pull.draft,
            "html_url": "https://github.com/\(owner)/\(repository)/pull/\(index + 1)",
            "head": ["ref": pull.head, "sha": closed[index] ?? refs[pull.head] ?? ""],
            "base": ["ref": pull.base, "sha": refs[pull.base] ?? ""],
        ]
    }

    // MARK: - Object store

    private func newSHA() -> String {
        counter += 1
        return "sha\(counter)"
    }

    private func storeBlob(_ data: Data) -> String {
        let sha = newSHA()
        blobs[sha] = data
        return sha
    }

    /// Applies path changes to a tree; returns `nil` for a tree left empty.
    private func apply(_ treeSHA: String?, _ changes: [([String], String, String?)]) -> String? {
        var items = treeSHA.flatMap { trees[$0] } ?? [:]
        let groups = Dictionary(grouping: changes.filter { !$0.0.isEmpty }, by: { $0.0[0] })
        for (name, group) in groups {
            if let direct = group.last(where: { $0.0.count == 1 }) {
                items[name] = direct.2.map { Item(mode: direct.1, type: "blob", sha: $0) }
            }
            let nested = group.filter { $0.0.count > 1 }.map { (Array($0.0.dropFirst()), $0.1, $0.2) }
            if !nested.isEmpty {
                let subtree = items[name].flatMap { $0.type == "tree" ? $0.sha : nil }
                items[name] = apply(subtree, nested).map { Item(mode: "040000", type: "tree", sha: $0) }
            }
        }
        guard !items.isEmpty else { return nil }
        let sha = newSHA()
        trees[sha] = items
        return sha
    }

    private func descends(_ sha: String, from ancestor: String) -> Bool {
        var queue = [sha]
        var seen: Set<String> = []
        while let next = queue.popLast() {
            if next == ancestor { return true }
            guard seen.insert(next).inserted else { continue }
            queue.append(contentsOf: commits[next]?.parents ?? [])
        }
        return false
    }

    // MARK: - Responses

    private static let notFound = json(["message": "Not Found"], status: 404)
    private static let invalid = json(["message": "Invalid request"], status: 422)

    private static func json(_ object: [String: Any], status: Int = 200) -> HTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        return HTTPResponse(statusCode: status, headers: ["Content-Type": "application/json"], body: data)
    }

    private static func reference(_ branch: String, _ sha: String, status: Int = 200) -> HTTPResponse {
        json(["ref": "refs/heads/\(branch)", "object": ["sha": sha, "type": "commit"]], status: status)
    }

    private static func commitJSON(_ sha: String, _ commit: Commit, status: Int = 200) -> HTTPResponse {
        json([
            "sha": sha, "message": commit.message, "tree": ["sha": commit.tree],
            "parents": commit.parents.map { ["sha": $0] },
        ], status: status)
    }
}
