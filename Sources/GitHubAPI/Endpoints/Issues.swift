// SPDX-License-Identifier: Apache-2.0
import Foundation

extension GitHubClient {
    // MARK: - Issues

    /// Returns the first page of a repository's issues.
    ///
    /// GitHub lists pull requests here too, and they count towards the page
    /// size. A page can contain only pull requests and still have a next
    /// page, so follow the pages until ``nextPage(after:)`` returns `nil`:
    ///
    /// ```swift
    /// var page: GitHubPage<GitHubIssue>? = try await client.issues(
    ///     owner: "ThorFuchs", repository: "Swift-GitHub", state: .all
    /// )
    /// while let current = page {
    ///     for issue in current.items where !issue.isPullRequest {
    ///         print(issue.number, issue.title)
    ///     }
    ///     page = try await client.nextPage(after: current)
    /// }
    /// ```
    ///
    /// - Parameters:
    ///   - owner: The owner's login.
    ///   - repository: The repository name.
    ///   - state: Which issues to list, by state.
    ///   - milestone: Which issues to list, by milestone; `nil` for all.
    ///   - perPage: Issues and pull requests per page, up to 100.
    /// - Returns: The first page.
    /// - Throws: ``GitHubError``, or the transport's error.
    public func issues(
        owner: String,
        repository: String,
        state: GitHubStateFilter,
        milestone: GitHubMilestoneFilter? = nil,
        perPage: Int = 100
    ) async throws -> GitHubPage<GitHubIssue> {
        var query = [URLQueryItem(name: "state", value: state.rawValue)]
        if let milestone {
            query.append(URLQueryItem(name: "milestone", value: milestone.queryValue))
        }
        query.append(URLQueryItem(name: "per_page", value: String(min(max(perPage, 1), 100))))
        return try await page(path: RepositoryPath.repository(owner, repository) + "/issues", query: query)
    }

    /// Returns an issue, or the pull request with that number.
    ///
    /// - Parameters:
    ///   - owner: The owner's login.
    ///   - repository: The repository name.
    ///   - number: The number in the repository, not the ``GitHubIssue/id``.
    /// - Returns: The issue; check ``GitHubIssue/isPullRequest``.
    /// - Throws: ``GitHubError/notFound(message:)`` if it doesn't exist or the
    ///   token can't see it, and ``GitHubError/http(statusCode:message:)``
    ///   with status 410 if it was deleted.
    public func issue(owner: String, repository: String, number: Int) async throws -> GitHubIssue {
        try await request(path: RepositoryPath.repository(owner, repository) + "/issues/\(number)")
    }
}
