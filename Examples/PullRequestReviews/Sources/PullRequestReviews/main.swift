// SPDX-License-Identifier: Apache-2.0
// Reads a synthetic pull request, all its reviews and the pull request again,
// while the script changes something in between. Nothing leaves this process.
// Exits with 1 if a step differs from what's expected.
// Usage: swift run PullRequestReviews
import Foundation
import GitHubAPI

struct Reading {
    var before: GitHubPullRequest
    var reviews: [GitHubPullRequestReview]
    var after: GitHubPullRequest

    /// Whether both readings name the same commits. Either branch can still
    /// move after the second one.
    var isStable: Bool {
        guard let head = before.headSHA, let base = before.baseSHA else { return false }
        return head == after.headSHA && base == after.baseSHA
    }
}

func read(_ client: GitHubClient) async throws -> Reading {
    let before = try await client.pullRequest(owner: "octocat", repository: "Hello-World", number: 8)
    var reviews: [GitHubPullRequestReview] = []
    var page: GitHubPage<GitHubPullRequestReview>? = try await client.pullRequestReviews(
        owner: "octocat", repository: "Hello-World", number: 8
    )
    while let current = page {
        reviews += current.items
        page = try await client.nextPage(after: current)
    }
    let after = try await client.pullRequest(owner: "octocat", repository: "Hello-World", number: 8)
    return Reading(before: before, reviews: reviews, after: after)
}

func check(_ condition: Bool, _ step: String) {
    print(condition ? "ok      " : "FAILED  ", step)
    if !condition { exit(1) }
}

let gitHub = ScriptedGitHub(.nothing)
let client = GitHubClient(token: nil, transport: gitHub)
let quiet = try await read(client)
check(quiet.isStable, "both readings name the same head and base")
check(quiet.before.head?.repository?.id == 2_002 && quiet.before.base?.repository?.id == 1_001,
      "the head is in a fork, although both branches are called main")
check(quiet.reviews.map(\.id) == [80, 81, 82, 83], "all reviews over a short page")
check(quiet.reviews.filter { $0.commitSHA != quiet.after.headSHA }.map(\.id) == [80], "an approval of an earlier commit")
check(quiet.reviews[1].state == .dismissed, "a dismissed review")
check(quiet.reviews.filter { $0.author?.id == 1 }.map(\.state) == [.approved, .changesRequested],
      "two reviews by one person")
check(quiet.reviews[3].author == nil, "a review without an author")

let movedBase = try await read(GitHubClient(token: nil, transport: ScriptedGitHub(.baseMoves)))
check(!movedBase.isStable && movedBase.before.headSHA == movedBase.after.headSHA, "the base moved, the head didn't")

let replaced = try await read(GitHubClient(token: nil, transport: ScriptedGitHub(.headIsReplaced)))
check(!replaced.isStable && replaced.reviews.allSatisfy { $0.commitSHA != replaced.after.headSHA },
      "the head was replaced, no review is about the new one")

let deleted = try await read(GitHubClient(token: nil, transport: ScriptedGitHub(.forkIsDeleted)))
check(deleted.after.head?.repository == nil && deleted.after.headSHA == ScriptedGitHub.head,
      "the fork was deleted, its commit is still known")

let refusals: [(ScriptedGitHub.Event, GitHubError, String)] = [
    (.secondPageIsRefused, .forbidden(message: "No access"), "missing access on page 2 isn't a complete list"),
    (.secondPageIsThrottled, .rateLimited(rateLimit: nil, retryAfter: .seconds(30)), "nor is a rate limit"),
]
for (event, expected, step) in refusals {
    do {
        _ = try await read(GitHubClient(token: nil, transport: ScriptedGitHub(event)))
        check(false, step)
    } catch let error as GitHubError {
        check(error == expected, step)
    }
}

let review = try await client.createPullRequestReview(
    owner: "octocat", repository: "Hello-World", number: 8,
    commitSHA: ScriptedGitHub.head, event: .comment, body: "Read on this commit."
)
let posts = await gitHub.posts
check(review.commitSHA == ScriptedGitHub.head && posts == 1, "a review of exactly the commit that was read, sent once")
print("Complete")
