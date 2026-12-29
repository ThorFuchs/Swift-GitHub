# Live test for conditional commits

The default tests need no network or credentials. This optional test sends two
real writers to one disposable branch and checks that exactly one commits.

Use a scratch repository without branch rules for new branches, and a token
with *Contents: read and write* for it only.

```sh
export SWIFT_GITHUB_LIVE_REPOSITORY=OWNER/SCRATCH
export SWIFT_GITHUB_LIVE_TOKEN=...
swift test --filter LiveCommitTests
```

The test creates a branch `swift-github-live-<UUID>` at the default branch's
commit. Both writers expect that commit and add different files. One must get
a commit, the other `GitHubCommitError.staleHead`, and the branch must point
to the winner's commit. The test then deletes the branch. If it stops early,
delete the branch by hand.

Without both variables, the test is reported as skipped. Report its result
separately from the mocked tests.
