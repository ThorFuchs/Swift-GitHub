# Swift-GitHub 0.4.0

`GitHubWorkspace` can now settle publish conflicts and open a pull request
that a publish couldn't open. `GitHubAPI` can list and read pull requests. All
additions are source compatible with 0.3.0.

## GitHubWorkspace

- **Resolving conflicts.** `update()` moves the workspace to the branch's
  current commit, keeps the unpublished changes and returns a
  `WorkspaceConflict` for each file changed on both sides, with the common
  base, your version and the branch's. `resolve(_:with:)` settles one with the
  content you choose; `nil` deletes the file. If the file changes on the
  branch again, the next `publish` reports a new conflict.
- The library compares whole files and doesn't merge text. The app supplies
  the merge or asks a person.
- **Opening a missing pull request.** If a publish made its branch but not the
  pull request, pass the `PullRequestFailure` to `openPullRequest(after:)`. It
  looks for the pull request first and opens one only if there's none, so an
  answer lost on the way doesn't lead to a second one. It can also return a
  pull request that was closed or merged meanwhile; check its `state`.
  `PullRequestFailure.options` holds the title, text and draft state.
- `entries(in:)` also lists your changed files that someone else deleted.

## GitHubAPI

- `pullRequests(owner:repository:state:head:base:perPage:)` lists pull
  requests, and `pullRequest(owner:repository:number:)` returns one.
- `GitHubPullRequest` has `headBranch`, `headSHA`, `baseBranch` and `mergedAt`.

## Tested with simulated responses

Updating, resolving, publishing and opening pull requests are tested against
simulated GitHub responses, not yet against GitHub itself. Reading pull
requests was also checked against GitHub.

## Upgrading

A requirement of `from: "0.3.0"` already accepts this version. With
`.upToNextMinor`, raise it to `0.4.0`.

## Requirements

Swift 6.4, Swift-JSON 1.12 or later, or 2.x. Platforms are the same as in
0.3.0.
