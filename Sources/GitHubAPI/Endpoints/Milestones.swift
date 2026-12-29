// SPDX-License-Identifier: Apache-2.0
import Foundation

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
}
