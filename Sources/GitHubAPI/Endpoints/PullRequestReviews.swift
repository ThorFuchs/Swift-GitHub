// SPDX-License-Identifier: Apache-2.0
import Foundation

extension GitHubClient {
    // MARK: - Pull request reviews

    /// Returns the first page of a pull request's reviews, oldest first.
    ///
    /// A person can appear more than once, and reviews of earlier commits stay
    /// in the list. A page can hold fewer reviews than `perPage` and still
    /// have a next page, so follow the pages until ``nextPage(after:)``
    /// returns `nil`.
    ///
    /// - Parameters:
    ///   - owner: The owner's login.
    ///   - repository: The repository name.
    ///   - number: The pull request's number, not the ``GitHubPullRequest/id``.
    ///   - perPage: Reviews per page, up to 100.
    /// - Returns: The first page.
    /// - Throws: ``GitHubError``, or the transport's error.
    public func pullRequestReviews(
        owner: String,
        repository: String,
        number: Int,
        perPage: Int = 100
    ) async throws -> GitHubPage<GitHubPullRequestReview> {
        try await page(
            path: RepositoryPath.repository(owner, repository) + "/pulls/\(number)/reviews",
            query: [URLQueryItem(name: "per_page", value: String(min(max(perPage, 1), 100)))]
        )
    }

    /// Returns a review.
    ///
    /// - Parameters:
    ///   - owner: The owner's login.
    ///   - repository: The repository name.
    ///   - number: The pull request's number, not the ``GitHubPullRequest/id``.
    ///   - id: The ``GitHubPullRequestReview/id``.
    /// - Returns: The review as it is now.
    /// - Throws: ``GitHubError/notFound(message:)`` if the pull request has no
    ///   such review or the token can't see it, another ``GitHubError``, or
    ///   the transport's error.
    public func pullRequestReview(
        owner: String,
        repository: String,
        number: Int,
        id: Int64
    ) async throws -> GitHubPullRequestReview {
        try await request(path: RepositoryPath.repository(owner, repository) + "/pulls/\(number)/reviews/\(id)")
    }

    /// Submits a review of a given commit.
    ///
    /// Pass the commit you reviewed, not the one that is the head when you
    /// send. GitHub would otherwise take the latest commit, so this method
    /// always sends the SHA and has no default for the event. It doesn't check
    /// whether the commit is still the head, and it never merges.
    ///
    /// The request is sent once and never repeated. A transport error, a
    /// cancellation, a 5xx status or ``GitHubError/invalidResponse(_:)``
    /// leaves open whether the review exists. See <doc:PullRequestReviews> for
    /// what to do then.
    ///
    /// - Parameters:
    ///   - owner: The owner's login.
    ///   - repository: The repository name.
    ///   - number: The pull request's number, not the ``GitHubPullRequest/id``.
    ///   - commitSHA: The full SHA of the commit that was reviewed.
    ///   - event: What the review does.
    ///   - body: The text. ``GitHubReviewEvent/requestChanges`` and
    ///     ``GitHubReviewEvent/comment`` need one.
    /// - Returns: The review as GitHub stored it. Compare its
    ///   ``GitHubPullRequestReview/commitSHA`` with yours.
    /// - Throws: ``GitHubReviewRequestError`` before anything is sent;
    ///   ``GitHubError/validationFailed(message:)`` if, for example, the
    ///   commit isn't part of the pull request; another ``GitHubError``, or
    ///   the transport's error.
    public func createPullRequestReview(
        owner: String,
        repository: String,
        number: Int,
        commitSHA: String,
        event: GitHubReviewEvent,
        body: String? = nil
    ) async throws -> GitHubPullRequestReview {
        struct Body: Encodable {
            var commitSHA: String
            var event: String
            var body: String?

            enum CodingKeys: String, CodingKey {
                case event, body
                case commitSHA = "commit_id"
            }
        }
        guard CommitSHA.isValid(commitSHA) else {
            throw GitHubReviewRequestError.invalidCommitSHA(commitSHA)
        }
        let isBlank = (body ?? "").allSatisfy(\.isWhitespace)
        guard event == .approve || !isBlank else {
            throw GitHubReviewRequestError.missingBody(event)
        }
        return try await request(
            .post,
            path: RepositoryPath.repository(owner, repository) + "/pulls/\(number)/reviews",
            body: GitHubJSON.encode(Body(commitSHA: commitSHA, event: event.rawValue, body: body))
        )
    }
}
