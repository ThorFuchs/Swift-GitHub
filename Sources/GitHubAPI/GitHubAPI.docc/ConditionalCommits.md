# Committing on a reviewed state

Commit files only if the branch still points to the commit you reviewed.

## Overview

Suppose you read commit H and prepare a change to `report.md` that is based on
`rules.json`. Someone else then changes only `rules.json`. Your file has no
conflict, but your review no longer holds.
``GitHubClient/commitFiles(owner:repository:branch:expectedHeadSHA:message:changes:)``
covers this case: GitHub compares the branch with the expected commit and
commits in one operation.

```swift
let reviewed = try await client.branchReference(owner: owner, repository: repository, branch: "main").objectSHA
let rules = try await client.fileData(owner: owner, repository: repository, path: "rules.json", ref: reviewed)
let report = makeReport(from: rules)

do {
    let commit = try await client.commitFiles(
        owner: owner, repository: repository, branch: "main",
        expectedHeadSHA: reviewed, message: "Update the report",
        changes: [.write(path: "report.md", content: report)]
    )
    print("Committed \(commit.sha)")
} catch GitHubCommitError.staleHead {
    // Read the new state and review again.
} catch GitHubCommitError.outcomeUnknown {
    // Read the branch before doing anything else.
} catch is CancellationError {
    // Read the branch before you try again.
}
```

### Read the branch after an unknown outcome

``GitHubCommitError/outcomeUnknown(_:)`` means that the request was handed
over, but no clear answer came back: the connection dropped, GitHub answered
with a server error or its answer named no commit. Keep your change and read
the branch:

- It still points to the expected commit: nothing was committed so far. A
  request that is still under way can commit later.
- It points to another commit: read it with
  ``GitHubClient/commit(owner:repository:sha:)``. If its parent is the
  expected commit and its message and files are yours, it's your commit. If
  the branch moved further, look for yours among the ancestors.

An ID in the commit message helps you find your commit. It doesn't stop
GitHub from accepting a second one; only the expected commit does. Repeating
the call with the same expected commit can't commit twice while the branch
keeps its history. It can report
``GitHubCommitError/staleHead(expectedHeadSHA:message:)`` because of your own
first commit, though, so read the branch then too.

### Keep two files at one revision

Some files are only valid together, such as a page and the index of its links.
Read the branch once and pass the commit's SHA, not the branch's name, as `ref`
of every read. Otherwise the branch can move between two reads, and you get a
page and an index that never existed together. Write both files in one call:

```swift
let reviewed = try await client.branchReference(owner: owner, repository: repository, branch: "main").objectSHA
let page = try await client.fileData(owner: owner, repository: repository, path: "page.json", ref: reviewed)
let links = try await client.fileData(owner: owner, repository: repository, path: "links.json", ref: reviewed)

let commit = try await client.commitFiles(
    owner: owner, repository: repository, branch: "main",
    expectedHeadSHA: reviewed, message: "Add a link",
    changes: [.write(path: "page.json", content: newPage), .write(path: "links.json", content: newLinks)]
)
```

A change to the index alone also makes the expected commit stale. Then neither
file is written.

After an unknown outcome, only read. Look for the commit whose only parent is
the reviewed one, at the branch's head or among its ancestors, and read both
files at that commit's SHA:

- Both files are as you intended: the pair is in one commit. The bytes don't
  tell you who made it.
- One of them differs: this commit isn't yours, even if the other file matches.
- There's no such commit within the number of commits you're willing to read:
  the outcome stays open.

A moved branch alone shows nothing, and neither does one matching file. What
to do next is up to your app; the package doesn't decide or repeat the write.
The example package `Examples/TwoFileRevision` in the repository runs these
steps without a network.

### Read the branch after a cancellation

Cancellation passes unchanged, as in the rest of the client:
`CancellationError`, or the transport's own error such as `URLError.cancelled`.
A task cancelled before the request is handed over sends nothing. The error
doesn't tell you whether that was the case, so read the branch as above before
you try again. If GitHub's confirmation arrives in a cancelled task, you still
get the commit.

### Limits

- The branch must exist.
- Files are ordinary files. GitHub's operation has no file modes, so it can't
  add executables, symbolic links or submodules. Use
  ``GitHubClient/createTree(owner:repository:baseTreeSHA:changes:)`` for
  those.
- A call takes up to ``GitHubClient/maximumCommitChanges`` changes and
  ``GitHubClient/maximumCommitContentSize`` bytes of content. GitHub may
  refuse less.
- Each path appears once, and no path is both a file and a directory.
- It works with GitHub.com, GHE.com and GitHub Enterprise Server API roots
  that end in `/api/v3`. Other roots throw
  ``GitHubCommitError/unsupportedHost(_:)``. There's no fallback to a read
  followed by a reference update, because that isn't one operation.
- Branch protection applies. A refused commit throws
  ``GitHubCommitError/rejected(type:message:)``.

## Topics

- ``GitHubClient/commitFiles(owner:repository:branch:expectedHeadSHA:message:changes:)``
- ``GitHubClient/maximumCommitChanges``
- ``GitHubClient/maximumCommitContentSize``
- ``GitHubCommitError``
