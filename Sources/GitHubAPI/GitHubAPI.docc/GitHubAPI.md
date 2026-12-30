# ``GitHubAPI``

Read and change GitHub repositories through the REST API, without Git or a
local clone.

## Overview

`GitHubAPI` is the network layer for editing files directly on GitHub. It
runs on macOS, iOS and Linux, needs no `git` binary, and reads and writes
JSON with Swift-JSON.

Sign a user in with ``GitHubDeviceFlow``, then create a ``GitHubClient``
with the token:

```swift
let flow = GitHubDeviceFlow(clientID: "Iv1.0123456789abcdef")
let authorization = try await flow.start()
// Show authorization.userCode and open authorization.verificationURL.
let result = try await flow.waitForToken(authorization)

let client = GitHubClient(token: result.token)
let repositories = try await client.allItems(from: client.repositories())
let readme = try await client.fileData(owner: "ThorFuchs", repository: "Swift-GitHub", path: "README.md")
```

Every unsuccessful response throws a ``GitHubError``. The client never sends
the token to a host other than its API root, and ``GitHubToken`` never shows
the token in descriptions or logs.

## Topics

### Client

- ``GitHubClient``
- ``GitHubConfiguration``
- ``GitHubError``
- ``GitHubRateLimit``
- ``GitHubPage``

### Signing in

- ``GitHubSession``
- ``GitHubStoredCredential``
- ``GitHubCredentialStore``
- ``InMemoryCredentialStore``
- ``GitHubDeviceFlow``
- ``GitHubDeviceAuthorization``
- ``GitHubAccessToken``
- ``GitHubToken``
- ``GitHubCredentialProvider``
- ``StaticCredentialProvider``

### Accounts and repositories

- ``GitHubUser``
- ``GitHubRepository``
- ``GitHubBranch``

### Issues and milestones

- <doc:IssuesAndMilestones>
- <doc:IssueComments>
- ``GitHubIssue``
- ``GitHubIssueComment``
- ``GitHubMilestone``
- ``GitHubMilestoneReference``
- ``GitHubItemState``
- ``GitHubStateFilter``
- ``GitHubMilestoneFilter``
- ``GitHubIssueUpdate``
- ``GitHubMilestoneUpdate``
- ``GitHubFieldUpdate``

### Pull requests

- <doc:PullRequestReviews>
- ``GitHubPullRequest``
- ``GitHubPullRequestEndpoint``
- ``GitHubRepositoryReference``
- ``GitHubPullRequestReview``
- ``GitHubReviewState``
- ``GitHubReviewEvent``
- ``GitHubReviewRequestError``

### Files and Git data

- ``GitHubContents``
- ``GitHubContentEntry``
- ``GitHubFile``
- ``GitHubTree``
- ``GitHubBlob``

### Conditional commits

- <doc:ConditionalCommits>
- ``GitHubFileChange``
- ``GitHubBranchCommit``
- ``GitHubCommitError``

### Transport

- ``HTTPTransport``
- ``URLSessionTransport``
- ``HTTPRequest``
- ``HTTPResponse``
- ``HTTPMethod``
