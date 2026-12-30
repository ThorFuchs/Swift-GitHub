// SPDX-License-Identifier: Apache-2.0
public import Foundation

/// A Git reference, such as a branch.
public struct GitHubReference: Decodable, Hashable, Sendable {
    /// The full name, such as `refs/heads/main`.
    public var ref: String
    /// The SHA of the object it points to, for a branch a commit.
    public var objectSHA: String

    /// Creates a reference value.
    ///
    /// - Parameters:
    ///   - ref: The full name.
    ///   - objectSHA: The SHA it points to.
    public init(ref: String, objectSHA: String) {
        self.ref = ref
        self.objectSHA = objectSHA
    }

    private enum CodingKeys: String, CodingKey {
        case ref, object
    }

    private struct Object: Decodable {
        var sha: String
    }

    /// Decodes a reference from the API's JSON.
    ///
    /// - Parameter decoder: The decoder.
    /// - Throws: `DecodingError` if a required field is missing.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ref = try container.decode(String.self, forKey: .ref)
        objectSHA = try container.decode(Object.self, forKey: .object).sha
    }
}

/// A Git commit.
public struct GitHubCommit: Decodable, Hashable, Sendable {
    /// The commit SHA.
    public var sha: String
    /// The SHA of its root tree.
    public var treeSHA: String
    /// The SHAs of its parents.
    public var parentSHAs: [String]
    /// The commit message.
    public var message: String

    /// Creates a commit value.
    ///
    /// - Parameters:
    ///   - sha: The commit SHA.
    ///   - treeSHA: The root tree SHA.
    ///   - parentSHAs: The parent SHAs.
    ///   - message: The message.
    public init(sha: String, treeSHA: String, parentSHAs: [String], message: String) {
        self.sha = sha
        self.treeSHA = treeSHA
        self.parentSHAs = parentSHAs
        self.message = message
    }

    private enum CodingKeys: String, CodingKey {
        case sha, tree, parents, message
    }

    private struct Pointer: Decodable {
        var sha: String
    }

    /// Decodes a commit from the API's JSON.
    ///
    /// - Parameter decoder: The decoder.
    /// - Throws: `DecodingError` if a required field is missing.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sha = try container.decode(String.self, forKey: .sha)
        treeSHA = try container.decode(Pointer.self, forKey: .tree).sha
        parentSHAs = try container.decodeIfPresent([Pointer].self, forKey: .parents)?.map(\.sha) ?? []
        message = try container.decodeIfPresent(String.self, forKey: .message) ?? ""
    }
}

/// A change to one path when creating a tree with
/// ``GitHubClient/createTree(owner:repository:baseTreeSHA:changes:)``.
public struct GitHubTreeChange: Hashable, Sendable {
    /// The path from the root of the new tree.
    public var path: String
    /// The file mode, such as `100644`, `100755` or `120000`.
    public var mode: String
    /// The blob SHA to place at the path, or `nil` to delete the path.
    public var blobSHA: String?

    /// Creates a change.
    ///
    /// - Parameters:
    ///   - path: The path from the root of the new tree.
    ///   - mode: The file mode.
    ///   - blobSHA: The blob to place there, or `nil` to delete the path.
    public init(path: String, mode: String = "100644", blobSHA: String?) {
        self.path = path
        self.mode = mode
        self.blobSHA = blobSHA
    }

    /// Places a blob at a path.
    ///
    /// - Parameters:
    ///   - path: The path.
    ///   - blobSHA: The blob SHA.
    ///   - mode: The file mode.
    /// - Returns: The change.
    public static func write(_ path: String, blobSHA: String, mode: String = "100644") -> GitHubTreeChange {
        GitHubTreeChange(path: path, mode: mode, blobSHA: blobSHA)
    }

    /// Deletes a path.
    ///
    /// - Parameter path: The path.
    /// - Returns: The change.
    public static func delete(_ path: String) -> GitHubTreeChange {
        GitHubTreeChange(path: path, blobSHA: nil)
    }
}

/// A pull request.
public struct GitHubPullRequest: Decodable, Hashable, Sendable, Identifiable {
    /// The numeric ID.
    public var id: Int64
    /// The number in its repository.
    public var number: Int
    /// The title.
    public var title: String
    /// `open` or `closed`. A merged one is closed and has a ``mergedAt``.
    public var state: String
    /// Whether it's a draft. A closed pull request can be one too.
    public var isDraft: Bool
    /// The pull request's page.
    public var htmlURL: URL?
    /// The side with the changes, if GitHub reported it.
    public var head: GitHubPullRequestEndpoint?
    /// The side it merges into, if GitHub reported it.
    public var base: GitHubPullRequestEndpoint?
    /// When it was merged; `nil` if it wasn't.
    public var mergedAt: Date?

    /// Creates a pull request value.
    ///
    /// - Parameters:
    ///   - id: The numeric ID.
    ///   - number: The number.
    ///   - title: The title.
    ///   - state: `open` or `closed`.
    ///   - isDraft: Whether it's a draft.
    ///   - htmlURL: Its page.
    public init(id: Int64, number: Int, title: String, state: String = "open", isDraft: Bool = false, htmlURL: URL? = nil) {
        self.id = id
        self.number = number
        self.title = title
        self.state = state
        self.isDraft = isDraft
        self.htmlURL = htmlURL
    }

    /// The branch with the changes: the ``head``'s branch.
    public var headBranch: String? {
        get { head?.branch }
        set { Self.set(\.branch, of: &head, to: newValue) }
    }

    /// The latest commit of the branch with the changes: the ``head``'s SHA.
    public var headSHA: String? {
        get { head?.sha }
        set { Self.set(\.sha, of: &head, to: newValue) }
    }

    /// The branch it merges into: the ``base``'s branch.
    public var baseBranch: String? {
        get { base?.branch }
        set { Self.set(\.branch, of: &base, to: newValue) }
    }

    /// The commit of the base that GitHub reported: the ``base``'s SHA.
    public var baseSHA: String? {
        get { base?.sha }
        set { Self.set(\.sha, of: &base, to: newValue) }
    }

    private static func set(
        _ field: WritableKeyPath<GitHubPullRequestEndpoint, String?>,
        of endpoint: inout GitHubPullRequestEndpoint?,
        to value: String?
    ) {
        if endpoint == nil, value == nil { return }
        var changed = endpoint ?? GitHubPullRequestEndpoint()
        changed[keyPath: field] = value
        endpoint = changed
    }

    private enum CodingKeys: String, CodingKey {
        case id, number, title, state
        case isDraft = "draft"
        case htmlURL = "html_url"
        case head, base
        case mergedAt = "merged_at"
    }

    /// Decodes a pull request from the API's JSON.
    ///
    /// - Parameter decoder: The decoder.
    /// - Throws: `DecodingError` if a required field is missing.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int64.self, forKey: .id)
        number = try container.decode(Int.self, forKey: .number)
        title = try container.decode(String.self, forKey: .title)
        state = try container.decodeIfPresent(String.self, forKey: .state) ?? "open"
        isDraft = try container.decodeIfPresent(Bool.self, forKey: .isDraft) ?? false
        htmlURL = try container.decodeURLIfPresent(forKey: .htmlURL)
        head = try container.decodeIfPresent(GitHubPullRequestEndpoint.self, forKey: .head)
        base = try container.decodeIfPresent(GitHubPullRequestEndpoint.self, forKey: .base)
        mergedAt = try container.decodeDateIfPresent(forKey: .mergedAt)
    }
}
