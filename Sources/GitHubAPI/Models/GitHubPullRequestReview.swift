// SPDX-License-Identifier: Apache-2.0
public import Foundation

/// A review of a pull request.
///
/// It belongs to one commit. An approval doesn't move along when the pull
/// request gets new commits, and it says nothing about the base.
public struct GitHubPullRequestReview: Decodable, Hashable, Sendable, Identifiable {
    /// The numeric ID.
    public var id: Int64
    /// Who reviewed, or `nil` if GitHub names nobody, for example because the
    /// account was deleted.
    public var author: GitHubUser?
    /// The text. It's `nil` if GitHub sent none, and `""` if the review has an
    /// empty one.
    public var body: String?
    /// What the review says now.
    public var state: GitHubReviewState
    /// The commit that was reviewed, or `nil` if GitHub names none.
    public var commitSHA: String?
    /// When it was submitted; `nil` for a pending review.
    public var submittedAt: Date?
    /// The review's place on the pull request's page.
    public var htmlURL: URL?

    /// Creates a review value.
    ///
    /// - Parameters:
    ///   - id: The numeric ID.
    ///   - author: Who reviewed.
    ///   - body: The text.
    ///   - state: What the review says.
    ///   - commitSHA: The commit that was reviewed.
    ///   - submittedAt: When it was submitted.
    ///   - htmlURL: Its place on the pull request's page.
    public init(
        id: Int64,
        author: GitHubUser? = nil,
        body: String? = nil,
        state: GitHubReviewState,
        commitSHA: String? = nil,
        submittedAt: Date? = nil,
        htmlURL: URL? = nil
    ) {
        self.id = id
        self.author = author
        self.body = body
        self.state = state
        self.commitSHA = commitSHA
        self.submittedAt = submittedAt
        self.htmlURL = htmlURL
    }

    private enum CodingKeys: String, CodingKey {
        case id, body, state
        case author = "user"
        case commitSHA = "commit_id"
        case submittedAt = "submitted_at"
        case htmlURL = "html_url"
    }

    /// Decodes a review from the API's JSON.
    ///
    /// - Parameter decoder: The decoder.
    /// - Throws: `DecodingError` if a required field is missing.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int64.self, forKey: .id)
        author = try container.decodeIfPresent(GitHubUser.self, forKey: .author)
        body = try container.decodeIfPresent(String.self, forKey: .body)
        state = try container.decode(GitHubReviewState.self, forKey: .state)
        commitSHA = try container.decodeIfPresent(String.self, forKey: .commitSHA)
        submittedAt = try container.decodeDateIfPresent(forKey: .submittedAt)
        htmlURL = try container.decodeURLIfPresent(forKey: .htmlURL)
    }
}

/// What a review says.
public enum GitHubReviewState: Decodable, Hashable, Sendable {
    /// It approves the changes.
    case approved
    /// It asks for changes.
    case changesRequested
    /// It only comments.
    case commented
    /// Someone dismissed it, so it no longer counts as what it was.
    case dismissed
    /// It isn't submitted yet. Only its author sees it.
    case pending
    /// A state this package doesn't know, as GitHub wrote it.
    case unknown(String)

    /// Decodes a state from GitHub's name for it.
    ///
    /// - Parameter decoder: The decoder.
    /// - Throws: `DecodingError` if the value isn't a string.
    public init(from decoder: any Decoder) throws {
        let name = try decoder.singleValueContainer().decode(String.self)
        switch name {
        case "APPROVED": self = .approved
        case "CHANGES_REQUESTED": self = .changesRequested
        case "COMMENTED": self = .commented
        case "DISMISSED": self = .dismissed
        case "PENDING": self = .pending
        default: self = .unknown(name)
        }
    }
}

/// What a new review does.
public enum GitHubReviewEvent: String, Hashable, Sendable {
    /// Approves the changes.
    case approve = "APPROVE"
    /// Asks for changes. It needs a text.
    case requestChanges = "REQUEST_CHANGES"
    /// Comments without a decision. It needs a text.
    case comment = "COMMENT"
}

/// Why
/// ``GitHubClient/createPullRequestReview(owner:repository:number:commitSHA:event:body:)``
/// refused its arguments. Nothing was sent.
public enum GitHubReviewRequestError: Error, Hashable, Sendable, CustomStringConvertible {
    /// The commit isn't a full SHA.
    case invalidCommitSHA(String)
    /// The event needs a text, and there is none.
    case missingBody(GitHubReviewEvent)

    /// A readable summary.
    public var description: String {
        switch self {
        case .invalidCommitSHA(let sha): "\"\(sha)\" isn't a full commit SHA"
        case .missingBody(let event): "A review with \(event.rawValue) needs a text"
        }
    }
}
