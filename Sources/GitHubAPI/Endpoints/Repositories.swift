// SPDX-License-Identifier: Apache-2.0
public import Foundation

/// Paths for repository endpoints, with encoded segments.
enum RepositoryPath {
    static func repository(_ owner: String, _ name: String) -> String {
        "/repos/\(PercentEncoding.encode(owner))/\(PercentEncoding.encode(name))"
    }
}

extension GitHubClient {
    // MARK: - Users

    /// Returns the account the token belongs to.
    ///
    /// Use it to check a token after sign-in.
    ///
    /// - Returns: The signed-in account.
    /// - Throws: ``GitHubError/unauthorized(message:)`` without a valid token.
    public func authenticatedUser() async throws -> GitHubUser {
        try await request(path: "/user")
    }

    // MARK: - Repositories

    /// How ``GitHubClient/repositories(sort:perPage:)`` orders repositories.
    public enum RepositorySort: String, Sendable {
        /// Most recently pushed first.
        case pushed
        /// Most recently updated first.
        case updated
        /// Most recently created first.
        case created
        /// By full name.
        case fullName = "full_name"
    }

    /// Returns the first page of repositories the signed-in account can
    /// access: its own, its organizations' and those it collaborates on.
    ///
    /// - Parameters:
    ///   - sort: The order.
    ///   - perPage: Repositories per page, up to 100.
    /// - Returns: The first page.
    /// - Throws: ``GitHubError``, or the transport's error.
    public func repositories(sort: RepositorySort = .pushed, perPage: Int = 100) async throws -> GitHubPage<GitHubRepository> {
        try await page(path: "/user/repos", query: [
            URLQueryItem(name: "sort", value: sort.rawValue),
            URLQueryItem(name: "per_page", value: String(min(max(perPage, 1), 100))),
        ])
    }

    /// Returns a repository.
    ///
    /// - Parameters:
    ///   - owner: The owner's login.
    ///   - name: The repository name.
    /// - Returns: The repository.
    /// - Throws: ``GitHubError/notFound(message:)`` if it doesn't exist or
    ///   the token can't see it.
    public func repository(owner: String, name: String) async throws -> GitHubRepository {
        try await request(path: RepositoryPath.repository(owner, name))
    }

    /// Returns the first page of a repository's branches.
    ///
    /// - Parameters:
    ///   - owner: The owner's login.
    ///   - repository: The repository name.
    ///   - perPage: Branches per page, up to 100.
    /// - Returns: The first page.
    /// - Throws: ``GitHubError``, or the transport's error.
    public func branches(owner: String, repository: String, perPage: Int = 100) async throws -> GitHubPage<GitHubBranch> {
        try await page(
            path: RepositoryPath.repository(owner, repository) + "/branches",
            query: [URLQueryItem(name: "per_page", value: String(min(max(perPage, 1), 100)))]
        )
    }

    /// Creates a repository for the signed-in account.
    ///
    /// - Parameters:
    ///   - name: The repository name.
    ///   - description: A short description.
    ///   - isPrivate: Whether only invited people can see it.
    ///   - initializeWithReadme: Whether GitHub adds a first commit with a
    ///     README, so the default branch exists at once.
    /// - Returns: The new repository.
    /// - Throws: ``GitHubError/validationFailed(message:)`` if the name is
    ///   taken or invalid.
    public func createRepository(
        name: String,
        description: String? = nil,
        isPrivate: Bool = true,
        initializeWithReadme: Bool = true
    ) async throws -> GitHubRepository {
        struct Body: Encodable {
            var name: String
            var description: String?
            var isPrivate: Bool
            var autoInit: Bool

            enum CodingKeys: String, CodingKey {
                case name, description
                case isPrivate = "private"
                case autoInit = "auto_init"
            }

            func encode(to encoder: any Encoder) throws {
                var container = encoder.container(keyedBy: CodingKeys.self)
                try container.encode(name, forKey: .name)
                try container.encodeIfPresent(description, forKey: .description)
                try container.encode(isPrivate, forKey: .isPrivate)
                try container.encode(autoInit, forKey: .autoInit)
            }
        }
        let body = try GitHubJSON.encode(Body(
            name: name, description: description, isPrivate: isPrivate, autoInit: initializeWithReadme
        ))
        return try await request(.post, path: "/user/repos", body: body)
    }

    // MARK: - Contents

    /// Returns a file or a directory listing at a path.
    ///
    /// - Parameters:
    ///   - owner: The owner's login.
    ///   - repository: The repository name.
    ///   - path: The path from the repository root; empty for the root.
    ///   - ref: A branch, tag or commit SHA; `nil` for the default branch.
    /// - Returns: The file or the directory's entries.
    /// - Throws: ``GitHubError/notFound(message:)`` if the path doesn't exist.
    public func contents(owner: String, repository: String, path: String = "", ref: String? = nil) async throws -> GitHubContents {
        var apiPath = RepositoryPath.repository(owner, repository) + "/contents"
        let encodedPath = PercentEncoding.encodePath(path)
        if !encodedPath.isEmpty {
            apiPath += "/" + encodedPath
        }
        return try await request(path: apiPath, query: ref.map { [URLQueryItem(name: "ref", value: $0)] } ?? [])
    }

    /// Returns a file's content at a path, of any size up to 100 MB.
    ///
    /// Small files come from the contents endpoint; for files over 1 MB this
    /// reads the blob as well.
    ///
    /// - Parameters:
    ///   - owner: The owner's login.
    ///   - repository: The repository name.
    ///   - path: The file's path from the repository root.
    ///   - ref: A branch, tag or commit SHA; `nil` for the default branch.
    /// - Returns: The file, with ``GitHubFile/content`` set.
    /// - Throws: ``GitHubError/notFound(message:)`` if the path doesn't
    ///   exist, or ``GitHubError/invalidResponse(_:)`` if it's a directory.
    public func fileData(owner: String, repository: String, path: String, ref: String? = nil) async throws -> GitHubFile {
        guard case .file(var file) = try await contents(owner: owner, repository: repository, path: path, ref: ref) else {
            throw GitHubError.invalidResponse("\(path) is a directory")
        }
        if file.content == nil {
            file.content = try await blob(owner: owner, repository: repository, sha: file.sha).content
        }
        return file
    }

    // MARK: - Git data

    /// Returns a tree.
    ///
    /// - Parameters:
    ///   - owner: The owner's login.
    ///   - repository: The repository name.
    ///   - sha: A tree SHA, or a branch, tag or commit for its root tree.
    ///   - recursive: Whether to include all paths below the tree. GitHub
    ///     truncates very large trees; check ``GitHubTree/isTruncated``.
    /// - Returns: The tree.
    /// - Throws: ``GitHubError``, or the transport's error.
    public func tree(owner: String, repository: String, sha: String, recursive: Bool = false) async throws -> GitHubTree {
        try await request(
            path: RepositoryPath.repository(owner, repository) + "/git/trees/" + PercentEncoding.encodePath(sha),
            query: recursive ? [URLQueryItem(name: "recursive", value: "1")] : []
        )
    }

    /// Returns a blob.
    ///
    /// - Parameters:
    ///   - owner: The owner's login.
    ///   - repository: The repository name.
    ///   - sha: The blob SHA.
    /// - Returns: The blob, with its content decoded.
    /// - Throws: ``GitHubError``, or the transport's error.
    public func blob(owner: String, repository: String, sha: String) async throws -> GitHubBlob {
        try await request(path: RepositoryPath.repository(owner, repository) + "/git/blobs/" + PercentEncoding.encode(sha))
    }
}
