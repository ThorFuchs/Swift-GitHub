// SPDX-License-Identifier: Apache-2.0
public import Foundation

extension GitHubClient {
    // MARK: - Issue comments

    /// Returns the first page of an issue's comments, in ascending order of
    /// their IDs.
    ///
    /// A page can hold fewer comments than `perPage` and still have a next
    /// page, so follow the pages until ``nextPage(after:)`` returns `nil`. The
    /// pages aren't a snapshot: <doc:IssueComments> tells what can change
    /// between them.
    ///
    /// - Parameters:
    ///   - owner: The owner's login.
    ///   - repository: The repository name.
    ///   - number: The number of the issue or pull request.
    ///   - since: Only comments updated after this time, by GitHub's clock and
    ///     sent in whole seconds; `nil` for all.
    ///   - perPage: Comments per page, up to 100.
    /// - Returns: The first page.
    /// - Throws: ``GitHubError/notFound(message:)`` if the issue doesn't exist
    ///   or the token can't see it, ``GitHubError/http(statusCode:message:)``
    ///   with status 410 if it was deleted, another ``GitHubError``, or the
    ///   transport's error.
    public func issueComments(
        owner: String,
        repository: String,
        number: Int,
        since: Date? = nil,
        perPage: Int = 100
    ) async throws -> GitHubPage<GitHubIssueComment> {
        var query: [URLQueryItem] = []
        if let since {
            query.append(URLQueryItem(name: "since", value: GitHubDate.format(since)))
        }
        query.append(URLQueryItem(name: "per_page", value: String(min(max(perPage, 1), 100))))
        return try await page(
            path: RepositoryPath.repository(owner, repository) + "/issues/\(number)/comments", query: query
        )
    }

    /// Returns a comment.
    ///
    /// GitHub finds it by its ID alone, whichever issue of the repository it
    /// belongs to. Check that with
    /// ``GitHubIssueComment/belongs(toIssue:owner:repository:)``.
    ///
    /// - Parameters:
    ///   - owner: The owner's login.
    ///   - repository: The repository name.
    ///   - id: The ``GitHubIssueComment/id``, not the issue's number.
    /// - Returns: The comment as it is now.
    /// - Throws: ``GitHubError/notFound(message:)`` if it doesn't exist, was
    ///   deleted or the token can't see it, another ``GitHubError``, or the
    ///   transport's error.
    public func issueComment(owner: String, repository: String, id: Int64) async throws -> GitHubIssueComment {
        try await request(path: RepositoryPath.repository(owner, repository) + "/issues/comments/\(id)")
    }

    /// Adds a comment to an issue or pull request.
    ///
    /// The request is sent once and never repeated. A transport error, a
    /// cancellation, a 5xx status or ``GitHubError/invalidResponse(_:)``
    /// leaves open whether the comment exists. See <doc:IssueComments> for
    /// what to do then.
    ///
    /// - Parameters:
    ///   - owner: The owner's login.
    ///   - repository: The repository name.
    ///   - number: The number of the issue or pull request.
    ///   - body: The text.
    /// - Returns: The comment as GitHub created it, with its ID.
    /// - Throws: ``GitHubError/validationFailed(message:)`` if, for example,
    ///   the text is empty, another ``GitHubError``, or the transport's error.
    public func createIssueComment(
        owner: String,
        repository: String,
        number: Int,
        body: String
    ) async throws -> GitHubIssueComment {
        struct Body: Encodable {
            var body: String
        }
        return try await request(
            .post,
            path: RepositoryPath.repository(owner, repository) + "/issues/\(number)/comments",
            body: GitHubJSON.encode(Body(body: body))
        )
    }
}
