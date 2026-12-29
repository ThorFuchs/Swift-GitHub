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

    /// Creates an issue.
    ///
    /// GitHub ignores the milestone without an error if the token has no push
    /// access. Compare ``GitHubIssue/milestone`` of the result with what you
    /// asked for.
    ///
    /// The request is sent once and never repeated. See <doc:IssuesAndMilestones>
    /// for what to do when no answer arrives.
    ///
    /// - Parameters:
    ///   - owner: The owner's login.
    ///   - repository: The repository name.
    ///   - title: The title.
    ///   - body: The text.
    ///   - milestone: The number of its milestone.
    /// - Returns: The issue as GitHub created it.
    /// - Throws: ``GitHubError/validationFailed(message:)`` if, for example,
    ///   the milestone doesn't exist, another ``GitHubError``, or the
    ///   transport's error.
    public func createIssue(
        owner: String,
        repository: String,
        title: String,
        body: String? = nil,
        milestone: Int? = nil
    ) async throws -> GitHubIssue {
        struct Body: Encodable {
            var title: String
            var body: String?
            var milestone: Int?
        }
        let requestBody = try GitHubJSON.encode(Body(title: title, body: body, milestone: milestone))
        return try await request(.post, path: RepositoryPath.repository(owner, repository) + "/issues", body: requestBody)
    }

    /// Changes some fields of an issue and leaves the others alone.
    ///
    /// GitHub ignores a milestone change without an error if the token has no
    /// push access. Compare ``GitHubIssue/milestone`` of the result with what
    /// you asked for.
    ///
    /// - Parameters:
    ///   - owner: The owner's login.
    ///   - repository: The repository name.
    ///   - number: The number in the repository, not the ``GitHubIssue/id``.
    ///   - update: The fields to change.
    /// - Returns: The issue as it is on GitHub after the update.
    /// - Throws: ``GitHubError``, or the transport's error.
    public func updateIssue(
        owner: String,
        repository: String,
        number: Int,
        _ update: GitHubIssueUpdate
    ) async throws -> GitHubIssue {
        struct Body: Encodable {
            var update: GitHubIssueUpdate

            enum CodingKeys: String, CodingKey {
                case title, body, state, milestone
            }

            func encode(to encoder: any Encoder) throws {
                var container = encoder.container(keyedBy: CodingKeys.self)
                try container.encodeIfPresent(update.title, forKey: .title)
                try container.encodeUpdate(update.body, forKey: .body)
                try container.encodeIfPresent(update.state, forKey: .state)
                try container.encodeUpdate(update.milestone, forKey: .milestone)
            }
        }
        let body = try GitHubJSON.encode(Body(update: update))
        return try await request(.patch, path: RepositoryPath.repository(owner, repository) + "/issues/\(number)", body: body)
    }
}
