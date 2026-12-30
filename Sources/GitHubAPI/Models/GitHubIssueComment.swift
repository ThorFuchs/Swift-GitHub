// SPDX-License-Identifier: Apache-2.0
public import Foundation

/// A comment in the discussion of an issue or a pull request.
///
/// Comments on a pull request's diff and the texts of its reviews are
/// different resources with IDs of their own.
public struct GitHubIssueComment: Decodable, Hashable, Sendable, Identifiable {
    /// The numeric ID, which stays the same when the comment is edited.
    public var id: Int64
    /// The API address of the issue the comment belongs to.
    ///
    /// ``belongs(toIssue:owner:repository:)`` compares it with an issue.
    public var issueURL: URL
    /// The comment's place on the issue's page.
    public var htmlURL: URL
    /// Who wrote it, or `nil` if GitHub names nobody, for example because the
    /// account was deleted.
    public var author: GitHubUser?
    /// The text, or `nil` if GitHub sent none.
    public var body: String?
    /// When it was written.
    public var createdAt: Date
    /// When it was last updated. An edit moves it past ``createdAt``.
    public var updatedAt: Date

    /// Creates a comment value.
    ///
    /// - Parameters:
    ///   - id: The numeric ID.
    ///   - issueURL: The API address of its issue.
    ///   - htmlURL: Its place on the issue's page.
    ///   - author: Who wrote it.
    ///   - body: The text.
    ///   - createdAt: When it was written.
    ///   - updatedAt: When it was last updated.
    public init(
        id: Int64,
        issueURL: URL,
        htmlURL: URL,
        author: GitHubUser? = nil,
        body: String? = nil,
        createdAt: Date,
        updatedAt: Date
    ) {
        self.id = id
        self.issueURL = issueURL
        self.htmlURL = htmlURL
        self.author = author
        self.body = body
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// The number of the issue in its repository, from ``issueURL``.
    ///
    /// It's `nil` if the address doesn't have the form
    /// `…/repos/OWNER/REPOSITORY/issues/NUMBER`.
    public var issueNumber: Int? {
        origin?.number
    }

    /// The owner and name of the repository, from ``issueURL``, such as
    /// `ThorFuchs/Swift-GitHub`.
    ///
    /// It's `nil` if the address doesn't have the form
    /// `…/repos/OWNER/REPOSITORY/issues/NUMBER`.
    public var repositoryFullName: String? {
        origin.map { $0.owner + "/" + $0.repository }
    }

    /// Whether the comment belongs to an issue, according to ``issueURL``.
    ///
    /// Use it after a lookup by ID, which can return a comment from any issue
    /// of the repository. Letter case in the owner and repository doesn't
    /// matter. After a repository was renamed or an issue transferred, GitHub
    /// reports the new place, so the old one no longer matches.
    ///
    /// - Parameters:
    ///   - number: The issue's number in the repository.
    ///   - owner: The owner's login.
    ///   - repository: The repository name.
    /// - Returns: `true` if GitHub named exactly this issue.
    public func belongs(toIssue number: Int, owner: String, repository: String) -> Bool {
        guard let origin else { return false }
        return origin.number == number
            && origin.owner.lowercased() == owner.lowercased()
            && origin.repository.lowercased() == repository.lowercased()
    }

    /// The parts of `…/repos/OWNER/REPOSITORY/issues/NUMBER`.
    private var origin: (owner: String, repository: String, number: Int)? {
        let parts = issueURL.pathComponents.suffix(5).map { $0 }
        guard parts.count == 5, parts[0] == "repos", parts[3] == "issues", let number = Int(parts[4]) else {
            return nil
        }
        return (parts[1], parts[2], number)
    }

    private enum CodingKeys: String, CodingKey {
        case id, body
        case issueURL = "issue_url"
        case htmlURL = "html_url"
        case author = "user"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    /// Decodes a comment from the API's JSON.
    ///
    /// - Parameter decoder: The decoder.
    /// - Throws: `DecodingError` if a required field is missing.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int64.self, forKey: .id)
        issueURL = try container.decodeURL(forKey: .issueURL)
        htmlURL = try container.decodeURL(forKey: .htmlURL)
        author = try container.decodeIfPresent(GitHubUser.self, forKey: .author)
        body = try container.decodeIfPresent(String.self, forKey: .body)
        createdAt = try container.decodeDate(forKey: .createdAt)
        updatedAt = try container.decodeDate(forKey: .updatedAt)
    }
}
