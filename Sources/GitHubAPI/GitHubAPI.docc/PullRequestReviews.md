# Reading and writing pull request reviews

Find out which commits a pull request compares and which commit each review is
about.

## Overview

A pull request has two sides. Its ``GitHubPullRequest/head`` holds the changes
and its ``GitHubPullRequest/base`` receives them. A
``GitHubPullRequestEndpoint`` names the branch, the commit and the repository of
one side. A ``GitHubPullRequestReview`` is about one commit.

### Read both sides

```swift
let pullRequest = try await client.pullRequest(owner: "octocat", repository: "Hello-World", number: 8)
if let head = pullRequest.head, let base = pullRequest.base {
    print(head.repository?.fullName ?? "deleted repository", head.branch ?? "?", head.sha ?? "?")
    print(base.repository?.fullName ?? "?", base.branch ?? "?", base.sha ?? "?")
}
```

The head's repository is `nil` if the fork was deleted. Don't guess it from the
branch name or the author. Compare repositories by
``GitHubRepositoryReference/id``, because names change.

``GitHubPullRequest/state`` is `open` or `closed`. An open one can be a draft,
and a closed one is merged if ``GitHubPullRequest/mergedAt`` is set.

### Read the reviews of a candidate

Reading the pull request, its reviews and the pull request again are separate
requests. They lock neither branch. Compare both readings to find out whether
the candidate changed in the meantime:

```swift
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
guard let head = after.headSHA, head == before.headSHA,
      let base = after.baseSHA, base == before.baseSHA
else {
    return // The candidate or its base changed. Start again.
}
let current = reviews.filter { $0.commitSHA == head }
let outdated = reviews.filter { $0.commitSHA != head }
```

Equal readings show no change between them. Either branch can move right
after the second one.

What to look out for:

- **An outdated approval** stays ``GitHubReviewState/approved`` in the list.
  Only its ``GitHubPullRequestReview/commitSHA`` shows that it's about an
  earlier commit.
- **The base can move while the head stays.** The reviews don't change, but they
  were given against another base.
- **A dismissed review** is ``GitHubReviewState/dismissed`` and keeps its ID and
  commit. What it said before isn't part of the answer.
- **One person can review several times.** The list is in chronological order.
- **Missing data stays missing.** The author, the commit, the text and the time
  can be `nil`. A `nil` text isn't the same as an empty one. Don't count a
  review without a commit as current.
- **An unfinished list** isn't a list without objections. You have all reviews
  only when the loop ends normally; ``GitHubClient/allItems(from:limit:)`` stops
  at its limit without an error.

This package doesn't derive whether a pull request may be merged. That also
depends on branch rules and checks that reviews don't contain.

### Submit a review

Pass the commit that was reviewed. The event has no default, so nothing is
approved by accident:

```swift
let review = try await client.createPullRequestReview(
    owner: "octocat", repository: "Hello-World", number: 8,
    commitSHA: head, event: .requestChanges, body: "Please add a test."
)
guard review.commitSHA == head else {
    return // GitHub stored another commit than the reviewed one.
}
```

``GitHubReviewEvent/requestChanges`` and ``GitHubReviewEvent/comment`` need a
text. Without one, or without a full commit SHA, the method throws a
``GitHubReviewRequestError`` and sends nothing. It can't create pending reviews
or comments on lines of the diff.

### When no answer arrives

For the statuses 401, 403, 404, 422 and 429, GitHub refused the review. A
transport error, a cancellation, a 5xx status or
``GitHubError/invalidResponse(_:)`` leaves the outcome open: the review may
exist, or may still appear.

The client sends the request once and never repeats it. Read the reviews again
and look for new IDs with your account, the commit and the text. Someone using
the same account can have written an equal review, so a match is a hint and not a
proof, and no match doesn't prove a failure. Keep an unclear outcome as unclear
and let a person decide.

The package in `Examples/PullRequestReviews` runs these steps against a scripted
``HTTPTransport``, without a network or a token.

## Topics

### Pull requests

- ``GitHubPullRequest``
- ``GitHubPullRequestEndpoint``
- ``GitHubRepositoryReference``
- ``GitHubClient/pullRequest(owner:repository:number:)``

### Reviews

- ``GitHubPullRequestReview``
- ``GitHubReviewState``
- ``GitHubClient/pullRequestReviews(owner:repository:number:perPage:)``
- ``GitHubClient/pullRequestReview(owner:repository:number:id:)``

### Submitting

- ``GitHubReviewEvent``
- ``GitHubReviewRequestError``
- ``GitHubClient/createPullRequestReview(owner:repository:number:commitSHA:event:body:)``
