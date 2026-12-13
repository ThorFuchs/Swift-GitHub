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

### Publishing

- ``PublishTarget``
- ``PullRequestOptions``
- ``PublishResult``
