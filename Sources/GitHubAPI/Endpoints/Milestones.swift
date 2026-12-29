// SPDX-License-Identifier: Apache-2.0
public import Foundation

extension GitHubClient {
    // MARK: - Milestones

    /// Returns the first page of a repository's milestones.
    ///
    /// - Parameters:
    ///   - owner: The owner's login.
    ///   - repository: The repository name.
    ///   - state: Which milestones to list, by state.
    ///   - perPage: Milestones per page, up to 100.
    /// - Returns: The first page.
    /// - Throws: ``GitHubError``, or the transport's error.
    public func milestones(
        owner: String,
        repository: String,
        state: GitHubStateFilter,
        perPage: Int = 100
    ) async throws -> GitHubPage<GitHubMilestone> {
        try await page(path: RepositoryPath.repository(owner, repository) + "/milestones", query: [
            URLQueryItem(name: "state", value: state.rawValue),
            URLQueryItem(name: "per_page", value: String(min(max(perPage, 1), 100))),
        ])
    }

    /// Returns a milestone.
    ///
    /// - Parameters:
    ///   - owner: The owner's login.
    ///   - repository: The repository name.
    ///   - number: The number in the repository, not the ``GitHubMilestone/id``.
    /// - Returns: The milestone.
    /// - Throws: ``GitHubError/notFound(message:)`` if it doesn't exist or the
    ///   token can't see it.
    public func milestone(owner: String, repository: String, number: Int) async throws -> GitHubMilestone {
        try await request(path: RepositoryPath.repository(owner, repository) + "/milestones/\(number)")
    }

    /// Creates a milestone.
    ///
    /// The request is sent once and never repeated. See <doc:IssuesAndMilestones>
    /// for what to do when no answer arrives.
    ///
    /// - Parameters:
    ///   - owner: The owner's login.
    ///   - repository: The repository name.
    ///   - title: The title, unique in the repository.
    ///   - description: The description.
    ///   - dueOn: When it's due, sent in UTC with whole seconds.
    /// - Returns: The milestone as GitHub created it.
    /// - Throws: ``GitHubError/validationFailed(message:)`` if, for example,
    ///   the title is taken, another ``GitHubError``, or the transport's error.
    public func createMilestone(
        owner: String,
        repository: String,
        title: String,
        description: String? = nil,
        dueOn: Date? = nil
    ) async throws -> GitHubMilestone {
        let body = try GitHubJSON.encode(MilestoneBody(title: title, description: description, state: nil, dueOn: dueOn))
        return try await request(.post, path: RepositoryPath.repository(owner, repository) + "/milestones", body: body)
    }

    /// Changes some fields of a milestone and leaves the others alone.
    ///
    /// - Parameters:
    ///   - owner: The owner's login.
    ///   - repository: The repository name.
    ///   - number: The number in the repository, not the ``GitHubMilestone/id``.
    ///   - update: The fields to change.
    /// - Returns: The milestone as it is on GitHub after the update.
    /// - Throws: ``GitHubError``, or the transport's error.
    public func updateMilestone(
        owner: String,
        repository: String,
        number: Int,
        _ update: GitHubMilestoneUpdate
    ) async throws -> GitHubMilestone {
        let body = try GitHubJSON.encode(MilestoneBody(
            title: update.title, description: update.description, state: update.state, dueOn: update.dueOn
        ))
        return try await request(
            .patch, path: RepositoryPath.repository(owner, repository) + "/milestones/\(number)", body: body
        )
    }
}

/// A milestone's fields in a request; `nil` fields are left out.
private struct MilestoneBody: Encodable {
    var title: String?
    var description: String?
    var state: GitHubItemState?
    var dueOn: Date?

    enum CodingKeys: String, CodingKey {
        case title, description, state
        case dueOn = "due_on"
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(title, forKey: .title)
        try container.encodeIfPresent(description, forKey: .description)
        try container.encodeIfPresent(state, forKey: .state)
        try container.encodeIfPresent(dueOn.map(GitHubDate.format), forKey: .dueOn)
    }
}
