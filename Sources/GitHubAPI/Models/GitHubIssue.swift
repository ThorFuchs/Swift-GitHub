// SPDX-License-Identifier: Apache-2.0
public import Foundation

/// An issue, or a pull request where GitHub lists both.
///
/// GitHub's issue endpoints also return pull requests. Check
/// ``isPullRequest`` to tell them apart.
public struct GitHubIssue: Decodable, Hashable, Sendable, Identifiable {
    /// The numeric ID, unique across GitHub.
    public var id: Int64
    /// The number in its repository, which endpoints expect.
    public var number: Int
    /// The issue's page.
    public var htmlURL: URL
    /// The title.
    public var title: String
    /// The text, or `nil` if there's none.
    public var body: String?
    /// Whether it's open or closed.
    public var state: GitHubItemState
    /// When it was last updated.
    public var updatedAt: Date
    /// Its milestone, if any.
    public var milestone: GitHubMilestoneReference?
    /// Whether this is a pull request.
    public var isPullRequest: Bool

    /// Creates an issue value.
    ///
    /// - Parameters:
    ///   - id: The numeric ID.
    ///   - number: The number in its repository.
    ///   - htmlURL: The issue's page.
    ///   - title: The title.
    ///   - body: The text.
    ///   - state: Whether it's open or closed.
    ///   - updatedAt: When it was last updated.
    ///   - milestone: Its milestone.
    ///   - isPullRequest: Whether it's a pull request.
    public init(
        id: Int64,
        number: Int,
        htmlURL: URL,
        title: String,
        body: String? = nil,
        state: GitHubItemState = .open,
        updatedAt: Date,
        milestone: GitHubMilestoneReference? = nil,
        isPullRequest: Bool = false
    ) {
        self.id = id
        self.number = number
        self.htmlURL = htmlURL
        self.title = title
        self.body = body
        self.state = state
        self.updatedAt = updatedAt
        self.milestone = milestone
        self.isPullRequest = isPullRequest
    }

    private enum CodingKeys: String, CodingKey {
        case id, number, title, body, state, milestone
        case htmlURL = "html_url"
        case updatedAt = "updated_at"
        case pullRequest = "pull_request"
    }

    /// Decodes an issue from the API's JSON.
    ///
    /// - Parameter decoder: The decoder.
    /// - Throws: `DecodingError` if a required field is missing.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int64.self, forKey: .id)
        number = try container.decode(Int.self, forKey: .number)
        htmlURL = try container.decodeURL(forKey: .htmlURL)
        title = try container.decode(String.self, forKey: .title)
        body = try container.decodeIfPresent(String.self, forKey: .body)
        state = try container.decode(GitHubItemState.self, forKey: .state)
        updatedAt = try container.decodeDate(forKey: .updatedAt)
        milestone = try container.decodeIfPresent(GitHubMilestoneReference.self, forKey: .milestone)
        if container.contains(.pullRequest) {
            isPullRequest = try !container.decodeNil(forKey: .pullRequest)
        } else {
            isPullRequest = false
        }
    }
}

/// Which issues a list contains, by milestone.
public enum GitHubMilestoneFilter: Hashable, Sendable {
    /// Issues in the milestone with this number.
    case number(Int)
    /// Issues in any milestone.
    case any
    /// Issues without a milestone.
    case unassigned

    var queryValue: String {
        switch self {
        case .number(let number): String(number)
        case .any: "*"
        case .unassigned: "none"
        }
    }
}
