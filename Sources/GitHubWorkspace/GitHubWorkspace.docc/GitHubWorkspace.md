# ``GitHubWorkspace``

Edit a branch on GitHub and publish the edits as one commit, without a clone.

## Overview

A ``GitHubWorkspace`` shows a branch as it was when you opened it, plus your
unpublished changes. Reading loads one tree per directory and one blob per
file, on demand; trees are cached by SHA. Edits stay in a ``Changeset``
until ``GitHubWorkspace/publish(message:to:)`` uploads the new content,
builds a tree and a commit on the branch's current state and moves the
branch.

```swift
let workspace = try await GitHubWorkspace.open(client: client, owner: "ThorFuchs", repository: "notes")
for entry in try await workspace.entries(in: "docs") {
    print(entry.name, entry.status)
}
try await workspace.write(Data("# Notes\n".utf8), to: "README.md")
let result = try await workspace.publish(message: "Update the notes")
```

### Conflicts

Every change records the file's blob at the base commit. If the branch moved
before publishing, the workspace compares each changed file with the
branch's current version:

- Files only others changed are kept as they are now; the commit builds on
  the branch's current commit.
- If someone else changed, added or deleted one of your files,
  ``GitHubWorkspaceError/conflict(paths:)`` names them and nothing is
  published. Your changes stay.
- If the branch moves while publishing, the workspace tries again, up to
  three times.

### Resolving conflicts

``GitHubWorkspace/update()`` moves the workspace to the branch's current
commit, keeps your changes and returns a ``WorkspaceConflict`` for each file
changed on both sides, with the common base, your version and the branch's:

```swift
do {
    _ = try await workspace.publish(message: message)
} catch GitHubWorkspaceError.conflict {
    for conflict in try await workspace.update() {
        // merge(base:local:remote:) is yours: a text merge or a person's choice.
        let merged = try await merge(conflict.base, conflict.local, conflict.remote)
        try await workspace.resolve(conflict, with: merged)
    }
    // Show the result, then publish again.
}
```

- ``GitHubWorkspace/resolve(_:with:)`` takes the merged content, your version
  or the branch's; `nil` deletes the file. It changes only the local
  changeset.
- A resolved change is based on the version you compared with. If the file
  changes on the branch once more, publishing reports a new conflict instead
  of overwriting it.
- If you edit the file or update again before resolving, `resolve` throws
  ``WorkspaceVersionConflict`` and keeps the newer edit.
- Editing a conflicting file with ``GitHubWorkspace/write(_:to:)`` doesn't
  settle its conflict. ``GitHubWorkspace/discardChanges(to:)`` does: after an
  update the file reads as it is on the branch.
- Unresolved conflicts survive ``Changeset/encoded()``. Call
  ``GitHubWorkspace/update()`` after reopening to get them again.

The library compares whole files and never merges content itself.

### Conditional edits

An editor that saves later, such as an autosave, can hold content that is
older than the workspace's. ``GitHubWorkspace/observe(_:)`` returns a file's
content with its ``WorkspaceFileVersion``. Pass that version to
``GitHubWorkspace/write(_:to:expecting:)``,
``GitHubWorkspace/delete(_:expecting:)`` or
``GitHubWorkspace/discardChanges(to:expecting:)``. If the file changed in
the meantime, the edit throws ``WorkspaceVersionConflict`` and changes
nothing, so the newer edit stays.

- Any local change to a path gives it a new version: conditional and
  unconditional writes and deletions, ``GitHubWorkspace/move(_:to:)`` (both
  paths), ``GitHubWorkspace/discardChanges(to:)`` and
  ``GitHubWorkspace/discardAllChanges()``. Discarding a path without a change
  keeps its version.
- Publishing gives the published paths new versions. If the commit builds
  on others' commits, every path gets a new version, because files you
  didn't change may read differently now.
- Versions never repeat: writing the original content back doesn't revive
  an old version.
- A missing file has a version too. Writing with it creates the file, unless
  someone created it in the meantime.
- A version belongs to one workspace instance and one path. It isn't saved
  with the changeset: a reopened workspace starts new versions.
- The version and cancellation are checked after the last suspension, right
  before the changeset changes. A cancelled edit throws `CancellationError`
  and changes nothing.

Conditional edits only change the local changeset; they never send a commit
or move a branch. When to save, what to show on a conflict and when to
publish stay with the app.

### Editing while publishing

Publishing commits the changes as they were when it started. Edits made
while it uploads stay in the changeset:

- A file edited again stays pending, now based on the published blob and
  mode, so the next publish commits the newer content once.
- Edits to other files, deletions and moves stay as they are. If someone
  else changed one of those files on the branch in the meantime, the next
  publish reports a conflict instead of overwriting their change.
- Discarding a file while it's being published doesn't undo the commit;
  afterwards the file reads as published, with a new version.
- A second `publish` waits for the first and then publishes what's left.
- Cancelling before the branch moves throws `CancellationError` and keeps
  everything. A failed upload keeps everything too.
- When the commit is on a new branch but the pull request fails,
  ``PullRequestFailure`` carries the published commit. The workspace is on
  the new branch with only the remaining edits, so publishing again doesn't
  repeat the commit. ``GitHubWorkspace/openPullRequest(after:)`` opens the
  missing pull request, or returns it if the first attempt did arrive.

Save the changeset after publishing to keep the remaining edits; the
library doesn't persist anything itself.

### Saving unpublished work

``Changeset`` is `Codable`. Save it with ``Changeset/encoded()`` and reopen it
with ``GitHubWorkspace/init(client:changeset:)`` after
``Changeset/init(encoded:)``.

## Topics

### Workspace

- ``GitHubWorkspace``
- ``WorkspaceEntry``
- ``GitHubWorkspaceError``

### Changes

- ``Changeset``
- ``PendingChange``
- ``RepositoryLocation``

### Conflicts

- ``GitHubWorkspace/update()``
- ``GitHubWorkspace/resolve(_:with:)``
- ``WorkspaceConflict``

### Conditional edits

- ``WorkspaceFile``
- ``WorkspaceFileVersion``
- ``WorkspaceVersionConflict``

### Publishing

- ``PublishTarget``
- ``PullRequestOptions``
- ``PublishResult``
- ``PullRequestFailure``
- ``GitHubWorkspace/openPullRequest(after:)``
