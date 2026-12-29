// SPDX-License-Identifier: Apache-2.0
public import Foundation

/// Whether an issue or milestone is open or closed.
public enum GitHubItemState: String, Codable, Hashable, Sendable {
    /// Open.
    case open
    /// Closed.
    case closed
}

/// Which issues or milestones a list contains, by state.
public enum GitHubStateFilter: String, Hashable, Sendable {
    /// Only open ones.
    case open
    /// Only closed ones.
    case closed
    /// Open and closed ones.
    case all
}

/// Identifies a milestone, wherever the API mentions one.
///
/// ``GitHubIssue/milestone`` and ``GitHubMilestone/reference`` both use it.
/// Endpoints take the ``number``; the ``id`` is a different value.
public struct GitHubMilestoneReference: Decodable, Hashable, Sendable, Identifiable {
    /// The numeric ID, unique across GitHub.
    public var id: Int64
    /// The number in its repository, which endpoints expect.
    public var number: Int
    /// The title when GitHub answered.
    public var title: String

    /// Creates a reference.
    ///
    /// - Parameters:
    ///   - id: The numeric ID.
    ///   - number: The number in its repository.
    ///   - title: The title.
    public init(id: Int64, number: Int, title: String) {
        self.id = id
        self.number = number
        self.title = title
    }
}

/// A repository's milestone.
public struct GitHubMilestone: Decodable, Hashable, Sendable, Identifiable {
    /// The numeric ID, unique across GitHub.
    public var id: Int64
    /// The number in its repository, which endpoints expect.
    public var number: Int
    /// The milestone's page.
    public var htmlURL: URL
    /// The title.
    public var title: String
    /// The description, if set.
    public var description: String?
    /// Whether it's open or closed.
    public var state: GitHubItemState
    /// When it's due, if set.
    public var dueOn: Date?
    /// When it was last updated.
    public var updatedAt: Date
    /// When it was closed, or `nil` while it's open.
    public var closedAt: Date?
    /// How many open issues and pull requests it has.
    public var openIssueCount: Int
    /// How many closed issues and pull requests it has.
    public var closedIssueCount: Int

    /// The milestone as issues refer to it.
    public var reference: GitHubMilestoneReference {
        GitHubMilestoneReference(id: id, number: number, title: title)
    }

    /// Creates a milestone value.
    ///
    /// - Parameters:
    ///   - id: The numeric ID.
    ///   - number: The number in its repository.
    ///   - htmlURL: The milestone's page.
    ///   - title: The title.
    ///   - description: The description.
    ///   - state: Whether it's open or closed.
    ///   - dueOn: When it's due.
    ///   - updatedAt: When it was last updated.
    ///   - closedAt: When it was closed.
    ///   - openIssueCount: How many open issues it has.
    ///   - closedIssueCount: How many closed issues it has.
    public init(
        id: Int64,
        number: Int,
        htmlURL: URL,
        title: String,
        description: String? = nil,
        state: GitHubItemState = .open,
        dueOn: Date? = nil,
        updatedAt: Date,
        closedAt: Date? = nil,
        openIssueCount: Int = 0,
        closedIssueCount: Int = 0
    ) {
        self.id = id
        self.number = number
        self.htmlURL = htmlURL
        self.title = title
        self.description = description
        self.state = state
        self.dueOn = dueOn
        self.updatedAt = updatedAt
        self.closedAt = closedAt
        self.openIssueCount = openIssueCount
        self.closedIssueCount = closedIssueCount
    }

    private enum CodingKeys: String, CodingKey {
        case id, number, title, description, state
        case htmlURL = "html_url"
        case dueOn = "due_on"
        case updatedAt = "updated_at"
        case closedAt = "closed_at"
        case openIssueCount = "open_issues"
        case closedIssueCount = "closed_issues"
    }

    /// Decodes a milestone from the API's JSON.
    ///
    /// - Parameter decoder: The decoder.
    /// - Throws: `DecodingError` if a required field is missing.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int64.self, forKey: .id)
        number = try container.decode(Int.self, forKey: .number)
        htmlURL = try container.decodeURL(forKey: .htmlURL)
        title = try container.decode(String.self, forKey: .title)
        description = try container.decodeIfPresent(String.self, forKey: .description)
        state = try container.decode(GitHubItemState.self, forKey: .state)
        dueOn = try container.decodeDateIfPresent(forKey: .dueOn)
        updatedAt = try container.decodeDate(forKey: .updatedAt)
        closedAt = try container.decodeDateIfPresent(forKey: .closedAt)
        openIssueCount = try container.decode(Int.self, forKey: .openIssueCount)
        closedIssueCount = try container.decode(Int.self, forKey: .closedIssueCount)
    }
}
