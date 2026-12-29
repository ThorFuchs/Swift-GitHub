# Changelog

## Unreleased

- **Resolving conflicts.** `GitHubWorkspace.update()` moves the workspace to
  the branch's current commit, keeps the unpublished changes and returns a
  `WorkspaceConflict` for each file changed on both sides, with the common
  base, your version and the branch's. `resolve(_:with:)` settles one with
  the content you choose. A further change on the branch is reported as a
  new conflict. `entries(in:)` also lists changed files that someone else
  deleted.
- **Opening a missing pull request.** When a publish made its branch but not
  the pull request, `GitHubWorkspace.openPullRequest(after:)` takes the
  `PullRequestFailure` and opens it, or returns it if the first attempt did
  arrive. `PullRequestFailure.options` holds its title, text and draft state.
- **Reading pull requests.** `pullRequests(owner:repository:state:head:base:perPage:)`
  lists them and `pullRequest(owner:repository:number:)` returns one.
  `GitHubPullRequest` has `headBranch`, `headSHA`, `baseBranch` and `mergedAt`.

## 0.3.0

- **Issues** (#11). `issues(owner:repository:state:milestone:perPage:)` lists
  them, `issue(owner:repository:number:)` returns one, `createIssue` and
  `updateIssue` change them. `GitHubIssue.isPullRequest` marks the pull
  requests that GitHub lists among issues. A `GitHubIssueUpdate` sends only
  the fields it sets; `.clear` removes a milestone or text with JSON `null`.
- **Milestones** (#12). `milestones(owner:repository:state:perPage:)`,
  `milestone(owner:repository:number:)`, `createMilestone` and
  `updateMilestone` with `GitHubMilestone` and `GitHubMilestoneUpdate`. Due
  dates are sent in UTC. Issues and milestones share
  `GitHubMilestoneReference`.
- **Commits on a reviewed state** (#13).
  `commitFiles(owner:repository:branch:expectedHeadSHA:message:changes:)`
  commits only if the branch still points to the expected commit, checked by
  GitHub in the same operation. `GitHubCommitError` tells a moved branch, a
  refusal and an unknown outcome apart; cancellation passes unchanged.
  `GitHubWorkspace.publish` is
  unchanged.
- **Fixed: editing a file again could hide a conflict.** If someone else
  changed a file on the branch while you edited it during a publish, a later
  write or deletion of that file took their version as its base. The next
  `GitHubWorkspace.publish` then replaced their change without a conflict.
  A pending change now keeps its base until it's published or discarded. A
  moved executable also stays executable when it's edited again.
- A request whose task is cancelled before its body is encoded throws
  `CancellationError` with Swift-JSON 2 too, instead of Swift-JSON's error.

## 0.2.1

- Accepts Swift-JSON 2 as well as Swift-JSON 1, from 1.12.0. The newest releases of the platform
  packages can now be used in one app with Swift-GitHub.
- A cancelled request throws `CancellationError` with both versions of Swift-JSON. Swift-JSON 2 reports
  it with an error of its own.

## 0.2.0

Protects newer local drafts.

- **Conditional local edits** (#5). `GitHubWorkspace.observe(_:)` reads a
  file with its `WorkspaceFileVersion`; `write(_:to:expecting:)`,
  `delete(_:expecting:)` and `discardChanges(to:expecting:)` apply only if
  the file is still at that version and otherwise throw
  `WorkspaceVersionConflict`, keeping the newer edit. `version(of:)` returns
  a version without reading. The existing unconditional API is unchanged and
  also gives paths new versions.
- **Publishing keeps edits made while it runs** (#6). A publish commits
  the changes as they were when it started and removes only those that
  weren't edited since. Later edits stay pending, based on the published
  commit; files someone else changed on the branch meanwhile surface as a
  conflict on the next publish. Concurrent `publish` calls run one after
  another. Cancellation before the branch moves keeps everything. A pull
  request that fails after the branch was created throws
  `PullRequestFailure` with the published commit.
- Writes and deletions look up the file's base again if the base commit
  changed while they waited.
- `GitHubAPI`: a request cancelled while decoding throws `CancellationError`
  instead of `GitHubError.invalidResponse`.

## 0.1.0

First release.

- **Sign-in that lasts.** `GitHubSession` signs in with device flow or a
  personal access token, keeps the credential in a `GitHubCredentialStore`
  and renews expiring tokens five minutes early, sharing one renewal between
  concurrent requests. It is a `GitHubCredentialProvider`, so a client uses
  it directly. `KeychainCredentialStore` (Apple platforms) and
  `InMemoryCredentialStore` store `GitHubStoredCredential`.
  `GitHubDeviceFlow.refresh(_:)` renews a token; `GitHubToken` is `Codable`.

- **`GitHubWorkspace` module.** `GitHubWorkspace` edits a branch without a
  clone: `entries(in:)` lists directories with the unpublished changes,
  `contents(of:)`, `write(_:to:)`, `delete(_:)` and `move(_:to:)` edit files,
  and `publish(message:to:)` publishes everything as one commit on the branch
  or on a new branch with a pull request. A branch that moved is built upon;
  changes by others to the same files throw `conflict(paths:)` and keep the
  edits; a branch that moves while publishing is retried. Trees are loaded
  per directory and cached by SHA. `Changeset` is `Codable` for saving
  unpublished work.
- `GitHubAPI`: `branchReference`, `createBranch`, `updateBranch`, `commit`,
  `createBlob`, `createTree` with `GitHubTreeChange`, `createCommit` and
  `createPullRequest`, with `GitHubReference`, `GitHubCommit` and
  `GitHubPullRequest`.

- **`GitHubAPI` module.** `GitHubClient`, an actor for the GitHub REST API:
  - sends GitHub's required headers and the token from a
    `GitHubCredentialProvider`, asked before every request;
  - maps unsuccessful responses to `GitHubError`, including primary and
    secondary rate limits, and records the latest `GitHubRateLimit`;
  - follows `Link` headers with `nextPage(after:)` and `allItems(from:limit:)`,
    and refuses URLs outside its API root so the token never leaves it;
  - supports GitHub Enterprise Server API roots.
- Endpoints: `authenticatedUser()`, `repositories(sort:perPage:)`,
  `repository(owner:name:)`, `branches(owner:repository:perPage:)`,
  `createRepository(name:description:isPrivate:initializeWithReadme:)`,
  `contents(owner:repository:path:ref:)`, `fileData(owner:repository:path:ref:)`
  (any size up to 100 MB), `tree(owner:repository:sha:recursive:)` and
  `blob(owner:repository:sha:)`; `send(_:path:query:body:)` for the rest.
- `GitHubDeviceFlow` signs users in with OAuth device flow for GitHub Apps and
  OAuth apps, honouring `slow_down` and expiry.
- `HTTPTransport` with `URLSessionTransport` as the default.
- JSON through Swift-JSON 1.12.
