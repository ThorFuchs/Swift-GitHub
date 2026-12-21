# Swift-GitHub 0.2.0

Protects newer local drafts in `GitHubWorkspace`: a delayed save or discard
can no longer replace a newer edit, and edits made while publishing survive
it. All additions are source compatible with 0.1.0.

## GitHubWorkspace

- **Conditional local edits** (#5). `observe(_:)` reads a file with its
  `WorkspaceFileVersion` (`nil` content for a missing file);
  `write(_:to:expecting:)`, `delete(_:expecting:)` and
  `discardChanges(to:expecting:)` apply only if the file is still at that
  version, checked after the last suspension right before the changeset
  changes. Otherwise they throw `WorkspaceVersionConflict` and keep the
  newer edit. `version(of:)` returns a version without reading.
- Versions belong to one workspace instance and one path, never repeat and
  aren't saved with the changeset. Every local change gives a path a new
  version; publishing gives the published paths new versions, and every
  path when the commit builds on others' commits.
- **Publishing keeps edits made while it runs** (#6). A publish commits the
  changes as they were when it started and removes only those not edited
  since. A file edited again stays pending, based on the published blob and
  mode; other edits keep their base, so a change someone else made to them
  is reported as a conflict on the next publish instead of being
  overwritten.
- Concurrent `publish` calls run one after another. Cancelling before the
  branch moves throws `CancellationError` and keeps everything.
- `PullRequestFailure`: when the commit is on its new branch but the pull
  request can't be opened, the error carries the published commit, and
  publishing again doesn't repeat it.
- Writes and deletions look up the file's base again if the base commit
  changed while they waited.

## GitHubAPI

- A request cancelled while its response is decoded throws
  `CancellationError` instead of `GitHubError.invalidResponse`.

## Upgrading

Replace `0.1.0` with `0.2.0` in your package requirement. Apps that persist
the `Changeset` should save it again after `publish`, since it may still
hold edits made while publishing.

## Requirements

Swift-JSON 1.12 or later.
