// SPDX-License-Identifier: Apache-2.0

/// One side of a pull request, its head or its base, when GitHub answered.
///
/// Branches move. Two readings describe the same state only if their ``sha``
/// and the repository's ID are equal, whatever the branch is called.
public struct GitHubPullRequestEndpoint: Decodable, Hashable, Sendable {
    /// The branch name, without `refs/heads/` and without an owner.
    public var branch: String?
    /// The commit GitHub reported for this side.
    public var sha: String?
    /// The repository that holds the branch.
    ///
    /// It's `nil` if GitHub names none, for example because the fork was
    /// deleted. The branch name doesn't tell which repository it was.
    public var repository: GitHubRepositoryReference?

    /// Creates a value.
    ///
    /// - Parameters:
    ///   - branch: The branch name.
    ///   - sha: The commit.
    ///   - repository: The repository that holds the branch.
    public init(branch: String? = nil, sha: String? = nil, repository: GitHubRepositoryReference? = nil) {
        self.branch = branch
        self.sha = sha
        self.repository = repository
    }

    private enum CodingKeys: String, CodingKey {
        case sha
        case branch = "ref"
        case repository = "repo"
    }
}

/// Identifies a repository, wherever the API mentions one.
///
/// The ``id`` stays the same when a repository is renamed or transferred; the
/// ``fullName`` changes.
public struct GitHubRepositoryReference: Decodable, Hashable, Sendable, Identifiable {
    /// The numeric ID.
    public var id: Int64
    /// The owner and name when GitHub answered, such as
    /// `ThorFuchs/Swift-GitHub`.
    public var fullName: String

    /// Creates a reference.
    ///
    /// - Parameters:
    ///   - id: The numeric ID.
    ///   - fullName: The owner and name.
    public init(id: Int64, fullName: String) {
        self.id = id
        self.fullName = fullName
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case fullName = "full_name"
    }
}
