// SPDX-License-Identifier: Apache-2.0
public import Foundation

/// A repository.
public struct GitHubRepository: Decodable, Hashable, Sendable, Identifiable {
    /// The repository's numeric ID.
    public var id: Int64
    /// The name, such as `Swift-GitHub`.
    public var name: String
    /// The owner and name, such as `ThorFuchs/Swift-GitHub`.
    public var fullName: String
    /// The owning account.
    public var owner: GitHubUser
    /// Whether only invited people can see it.
    public var isPrivate: Bool
    /// The description, if set.
    public var description: String?
    /// The branch that opens by default.
    public var defaultBranch: String?
    /// The repository's page.
    public var htmlURL: URL?
    /// Whether it's a fork.
    public var isFork: Bool
    /// Whether it's archived and read-only.
    public var isArchived: Bool
    /// When something was last pushed.
    public var pushedAt: Date?
    /// What the token may do, if GitHub reported it.
    public var permissions: Permissions?

    /// What the token may do in a repository.
    public struct Permissions: Decodable, Hashable, Sendable {
        /// May administer it.
        public var admin: Bool
        /// May push to it.
        public var push: Bool
        /// May read it.
        public var pull: Bool

        /// Creates a permission set.
        ///
        /// - Parameters:
        ///   - admin: May administer it.
        ///   - push: May push to it.
        ///   - pull: May read it.
        public init(admin: Bool, push: Bool, pull: Bool) {
            self.admin = admin
            self.push = push
            self.pull = pull
        }
    }

    /// Creates a repository value.
    ///
    /// - Parameters:
    ///   - id: The numeric ID.
    ///   - name: The name.
    ///   - fullName: The owner and name.
    ///   - owner: The owning account.
    ///   - isPrivate: Whether only invited people can see it.
    ///   - description: The description.
    ///   - defaultBranch: The default branch.
    ///   - htmlURL: The repository's page.
    ///   - isFork: Whether it's a fork.
    ///   - isArchived: Whether it's archived.
    ///   - pushedAt: When something was last pushed.
    ///   - permissions: What the token may do.
    public init(
        id: Int64,
        name: String,
        fullName: String,
        owner: GitHubUser,
        isPrivate: Bool = false,
        description: String? = nil,
        defaultBranch: String? = "main",
        htmlURL: URL? = nil,
        isFork: Bool = false,
        isArchived: Bool = false,
        pushedAt: Date? = nil,
        permissions: Permissions? = nil
    ) {
        self.id = id
        self.name = name
        self.fullName = fullName
        self.owner = owner
        self.isPrivate = isPrivate
        self.description = description
        self.defaultBranch = defaultBranch
        self.htmlURL = htmlURL
        self.isFork = isFork
        self.isArchived = isArchived
        self.pushedAt = pushedAt
        self.permissions = permissions
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, owner, description, permissions
        case fullName = "full_name"
        case isPrivate = "private"
        case defaultBranch = "default_branch"
        case htmlURL = "html_url"
        case isFork = "fork"
        case isArchived = "archived"
        case pushedAt = "pushed_at"
    }

    /// Decodes a repository from the API's JSON.
    ///
    /// - Parameter decoder: The decoder.
    /// - Throws: `DecodingError` if a required field is missing.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int64.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        fullName = try container.decode(String.self, forKey: .fullName)
        owner = try container.decode(GitHubUser.self, forKey: .owner)
        isPrivate = try container.decodeIfPresent(Bool.self, forKey: .isPrivate) ?? false
        description = try container.decodeIfPresent(String.self, forKey: .description)
        defaultBranch = try container.decodeIfPresent(String.self, forKey: .defaultBranch)
        htmlURL = try container.decodeURLIfPresent(forKey: .htmlURL)
        isFork = try container.decodeIfPresent(Bool.self, forKey: .isFork) ?? false
        isArchived = try container.decodeIfPresent(Bool.self, forKey: .isArchived) ?? false
        pushedAt = try container.decodeDateIfPresent(forKey: .pushedAt)
        permissions = try container.decodeIfPresent(Permissions.self, forKey: .permissions)
    }
}

/// A branch.
public struct GitHubBranch: Decodable, Hashable, Sendable {
    /// The branch name.
    public var name: String
    /// The SHA of the commit the branch points to.
    public var commitSHA: String
    /// Whether branch protection rules apply.
    public var isProtected: Bool

    /// Creates a branch value.
    ///
    /// - Parameters:
    ///   - name: The branch name.
    ///   - commitSHA: The SHA of its commit.
    ///   - isProtected: Whether protection rules apply.
    public init(name: String, commitSHA: String, isProtected: Bool = false) {
        self.name = name
        self.commitSHA = commitSHA
        self.isProtected = isProtected
    }

    private enum CodingKeys: String, CodingKey {
        case name, commit
        case isProtected = "protected"
    }

    private struct Commit: Decodable {
        var sha: String
    }

    /// Decodes a branch from the API's JSON.
    ///
    /// - Parameter decoder: The decoder.
    /// - Throws: `DecodingError` if a required field is missing.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        commitSHA = try container.decode(Commit.self, forKey: .commit).sha
        isProtected = try container.decodeIfPresent(Bool.self, forKey: .isProtected) ?? false
    }
}
