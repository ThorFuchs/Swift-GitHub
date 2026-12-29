# Swift-GitHub 0.3.0

Adds issues, milestones and commits that land only on the branch state you
reviewed, and fixes a hidden conflict in `GitHubWorkspace` that could overwrite
someone else's change. All additions are source compatible with 0.2.1.

## GitHubAPI

- **Issues** (#11). `issues(owner:repository:state:milestone:perPage:)` lists
  them, `issue(owner:repository:number:)` returns one, `createIssue` and
  `updateIssue` change them. GitHub lists pull requests among issues;
  `GitHubIssue.isPullRequest` marks them. A `GitHubIssueUpdate` sends only the
  fields it sets, and `.clear` removes a milestone or text.
- **Milestones** (#12). `milestones(owner:repository:state:perPage:)`,
  `milestone(owner:repository:number:)`, `createMilestone` and
  `updateMilestone`. Due dates are sent in UTC.
- **Commits on a reviewed state** (#13).
  `commitFiles(owner:repository:branch:expectedHeadSHA:message:changes:)`
  commits only if the branch still points to the expected commit. GitHub
  checks this in the same operation. `GitHubCommitError` tells a moved branch,
  a refusal and an unknown outcome apart. After an unknown outcome or a
  cancellation, read the branch before you try again.
- A request whose task is cancelled before its body is encoded throws
  `CancellationError` with Swift-JSON 2 too, instead of Swift-JSON's error.

## GitHubWorkspace

- **Fixed: editing a file again could hide a conflict.** If someone else
  changed a file on the branch while you had an unpublished change to it, and
  a publish moved the workspace to the newer commit, editing or deleting that
  file again took their version as its base. The next publish then overwrote
  their change. A pending change now keeps its base, so `publish` throws
  `GitHubWorkspaceError.conflict`. 0.2.0 and 0.2.1 are affected too.
- A moved executable stays executable when it's edited again.

There are no API changes in this module.

## Tested with simulated responses

The new write operations (`createIssue`, `updateIssue`, `createMilestone`,
`updateMilestone` and `commitFiles`) are tested against simulated GitHub
responses, not yet against GitHub itself. `Documentation/LIVE-COMMIT-TEST.md`
describes an optional live test for `commitFiles` in a scratch repository.

## Upgrading

A requirement of `from: "0.2.1"` already accepts this version. With
`.upToNextMinor`, raise it to `0.3.0`.

## Requirements

Swift 6.4, Swift-JSON 1.12 or later, or 2.x. Platforms are the same as in
0.2.1.
