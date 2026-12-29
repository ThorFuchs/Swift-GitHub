// SPDX-License-Identifier: Apache-2.0
public import Foundation

extension GitHubClient {
    // MARK: - References

    /// Returns a branch's reference.
    ///
    /// - Parameters:
    ///   - owner: The owner's login.
    ///   - repository: The repository name.
    ///   - branch: The branch name, such as `main` or `feature/x`.
    /// - Returns: The reference, with the SHA of the branch's commit.
    /// - Throws: ``GitHubError/notFound(message:)`` if the branch doesn't exist.
    public func branchReference(owner: String, repository: String, branch: String) async throws -> GitHubReference {
        try await request(path: RepositoryPath.repository(owner, repository) + "/git/ref/heads/" + PercentEncoding.encodePath(branch))
    }

    /// Creates a branch at a commit.
    ///
    /// - Parameters:
    ///   - owner: The owner's login.
    ///   - repository: The repository name.
    ///   - branch: The new branch's name.
    ///   - commitSHA: The commit it starts at.
    /// - Returns: The new reference.
    /// - Throws: ``GitHubError/validationFailed(message:)`` if the branch exists.
    public func createBranch(owner: String, repository: String, branch: String, commitSHA: String) async throws -> GitHubReference {
        struct Body: Encodable {
            var ref: String
            var sha: String
        }
        let body = try GitHubJSON.encode(Body(ref: "refs/heads/" + branch, sha: commitSHA))
        return try await request(.post, path: RepositoryPath.repository(owner, repository) + "/git/refs", body: body)
    }

    /// Moves a branch to a commit.
    ///
    /// Without `force`, GitHub accepts only a fast-forward: the commit must
    /// descend from the branch's current commit.
    ///
    /// - Parameters:
    ///   - owner: The owner's login.
    ///   - repository: The repository name.
    ///   - branch: The branch name.
    ///   - commitSHA: The commit to move it to.
    ///   - force: Whether to allow moves that drop commits.
    /// - Returns: The updated reference.
    /// - Throws: ``GitHubError/validationFailed(message:)`` if the move isn't
    ///   a fast-forward and `force` is `false`.
    public func updateBranch(
        owner: String,
        repository: String,
        branch: String,
        commitSHA: String,
        force: Bool = false
    ) async throws -> GitHubReference {
        struct Body: Encodable {
            var sha: String
            var force: Bool
        }
        let body = try GitHubJSON.encode(Body(sha: commitSHA, force: force))
        return try await request(
            .patch,
            path: RepositoryPath.repository(owner, repository) + "/git/refs/heads/" + PercentEncoding.encodePath(branch),
            body: body
        )
    }

    // MARK: - Objects

    /// Returns a commit.
    ///
    /// - Parameters:
    ///   - owner: The owner's login.
    ///   - repository: The repository name.
    ///   - sha: The commit SHA.
    /// - Returns: The commit.
    /// - Throws: ``GitHubError``, or the transport's error.
    public func commit(owner: String, repository: String, sha: String) async throws -> GitHubCommit {
        try await request(path: RepositoryPath.repository(owner, repository) + "/git/commits/" + PercentEncoding.encode(sha))
    }

    /// Uploads file content as a blob.
    ///
    /// - Parameters:
    ///   - owner: The owner's login.
    ///   - repository: The repository name.
    ///   - content: The content, up to 100 MB.
    /// - Returns: The blob SHA.
    /// - Throws: ``GitHubError``, or the transport's error.
    public func createBlob(owner: String, repository: String, content: Data) async throws -> String {
        struct Body: Encodable {
            var content: String
            var encoding: String
        }
        struct Created: Decodable, Sendable {
            var sha: String
        }
        let body = try GitHubJSON.encode(Body(content: content.base64EncodedString(), encoding: "base64"))
        let created: Created = try await request(.post, path: RepositoryPath.repository(owner, repository) + "/git/blobs", body: body)
        return created.sha
    }

    /// Creates a tree from a base tree and changes to some of its paths.
    ///
    /// Paths may be nested, such as `docs/guide/intro.md`; GitHub creates or
    /// updates the trees between.
    ///
    /// - Parameters:
    ///   - owner: The owner's login.
    ///   - repository: The repository name.
    ///   - baseTreeSHA: The tree to start from, usually the parent commit's.
    ///   - changes: The paths to write or delete.
    /// - Returns: The new tree's SHA.
    /// - Throws: ``GitHubError``, or the transport's error.
    public func createTree(
        owner: String,
        repository: String,
        baseTreeSHA: String,
        changes: [GitHubTreeChange]
    ) async throws -> String {
        struct Entry: Encodable {
            var change: GitHubTreeChange

            enum CodingKeys: String, CodingKey {
                case path, mode, type, sha
            }

            func encode(to encoder: any Encoder) throws {
                var container = encoder.container(keyedBy: CodingKeys.self)
                try container.encode(change.path, forKey: .path)
                try container.encode(change.mode, forKey: .mode)
                try container.encode("blob", forKey: .type)
                if let sha = change.blobSHA {
                    try container.encode(sha, forKey: .sha)
                } else {
                    try container.encodeNil(forKey: .sha)
                }
            }
        }
        struct Body: Encodable {
            var baseTree: String
            var tree: [Entry]

            enum CodingKeys: String, CodingKey {
                case baseTree = "base_tree"
                case tree
            }
        }
        struct Created: Decodable, Sendable {
            var sha: String
        }
        let body = try GitHubJSON.encode(Body(baseTree: baseTreeSHA, tree: changes.map(Entry.init(change:))))
        let created: Created = try await request(.post, path: RepositoryPath.repository(owner, repository) + "/git/trees", body: body)
        return created.sha
    }

    /// Creates a commit. It doesn't move any branch; use
    /// ``updateBranch(owner:repository:branch:commitSHA:force:)`` for that.
    ///
    /// - Parameters:
    ///   - owner: The owner's login.
    ///   - repository: The repository name.
    ///   - message: The commit message.
    ///   - treeSHA: The commit's root tree.
    ///   - parentSHAs: Its parents, usually the branch's current commit.
    /// - Returns: The new commit. GitHub sets author and committer to the
    ///   token's account.
    /// - Throws: ``GitHubError``, or the transport's error.
    public func createCommit(
        owner: String,
        repository: String,
        message: String,
        treeSHA: String,
        parentSHAs: [String]
    ) async throws -> GitHubCommit {
        struct Body: Encodable {
            var message: String
            var tree: String
            var parents: [String]
        }
        let body = try GitHubJSON.encode(Body(message: message, tree: treeSHA, parents: parentSHAs))
        return try await request(.post, path: RepositoryPath.repository(owner, repository) + "/git/commits", body: body)
    }

    // MARK: - Pull requests

    /// Returns the first page of a repository's pull requests, newest first.
    ///
    /// - Parameters:
    ///   - owner: The owner's login.
    ///   - repository: The repository name.
    ///   - state: Which pull requests to list, by state. Merged ones are closed.
    ///   - head: Only those from this branch. A branch of a fork is written
    ///     `login:branch`; `nil` for all.
    ///   - base: Only those into this branch; `nil` for all.
    ///   - perPage: Pull requests per page, up to 100.
    /// - Returns: The first page.
    /// - Throws: ``GitHubError``, or the transport's error.
    public func pullRequests(
        owner: String,
        repository: String,
        state: GitHubStateFilter,
        head: String? = nil,
        base: String? = nil,
        perPage: Int = 100
    ) async throws -> GitHubPage<GitHubPullRequest> {
        var query = [URLQueryItem(name: "state", value: state.rawValue)]
        if let head {
            // GitHub ignores a head without its owner and lists everything.
            query.append(URLQueryItem(name: "head", value: head.contains(":") ? head : owner + ":" + head))
        }
        if let base {
            query.append(URLQueryItem(name: "base", value: base))
        }
        query.append(URLQueryItem(name: "per_page", value: String(min(max(perPage, 1), 100))))
        return try await page(path: RepositoryPath.repository(owner, repository) + "/pulls", query: query)
    }

    /// Returns a pull request.
    ///
    /// - Parameters:
    ///   - owner: The owner's login.
    ///   - repository: The repository name.
    ///   - number: The number in the repository, not the ``GitHubPullRequest/id``.
    /// - Returns: The pull request.
    /// - Throws: ``GitHubError/notFound(message:)`` if there's none with that
    ///   number, another ``GitHubError``, or the transport's error.
    public func pullRequest(owner: String, repository: String, number: Int) async throws -> GitHubPullRequest {
        try await request(path: RepositoryPath.repository(owner, repository) + "/pulls/\(number)")
    }

    /// Opens a pull request.
    ///
    /// - Parameters:
    ///   - owner: The owner's login.
    ///   - repository: The repository name.
    ///   - title: The title.
    ///   - head: The branch with the changes.
    ///   - base: The branch to merge them into.
    ///   - body: The description.
    ///   - isDraft: Whether to open it as a draft.
    /// - Returns: The pull request.
    /// - Throws: ``GitHubError/validationFailed(message:)`` if, for example,
    ///   the branches have no difference.
    public func createPullRequest(
        owner: String,
        repository: String,
        title: String,
        head: String,
        base: String,
        body: String? = nil,
        isDraft: Bool = false
    ) async throws -> GitHubPullRequest {
        struct Body: Encodable {
            var title: String
            var head: String
            var base: String
            var body: String?
            var draft: Bool

            func encode(to encoder: any Encoder) throws {
                var container = encoder.container(keyedBy: CodingKeys.self)
                try container.encode(title, forKey: .title)
                try container.encode(head, forKey: .head)
                try container.encode(base, forKey: .base)
                try container.encodeIfPresent(body, forKey: .body)
                try container.encode(draft, forKey: .draft)
            }

            enum CodingKeys: String, CodingKey {
                case title, head, base, body, draft
            }
        }
        let requestBody = try GitHubJSON.encode(Body(title: title, head: head, base: base, body: body, draft: isDraft))
        return try await request(.post, path: RepositoryPath.repository(owner, repository) + "/pulls", body: requestBody)
    }
}
