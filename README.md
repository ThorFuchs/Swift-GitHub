# Swift-GitHub

Edit GitHub repositories from Swift through the REST API, without Git or a
local clone. Built for [CodeDocs](https://github.com/ThorFuchs/CodeDocs), usable
by any app on macOS, iOS and Linux.

> Version 0.2. The API may change between minor versions until 1.0.

## Products

| Product | Contents |
| --- | --- |
| `GitHubAPI` | REST client, device flow sign-in, errors, rate limits, pages; accounts, repositories, branches, contents, Git data (references, commits, trees, blobs), pull requests, issues, milestones and commits on an expected branch state |
| `GitHubWorkspace` | Edit a branch without a clone: browse it, collect changes as unpublished edits, publish them as one commit or as a new branch with a pull request |

## Usage

```swift
import GitHubAPI

// Sign in once with device flow; store the token in the keychain.
let flow = GitHubDeviceFlow(clientID: "Iv1.0123456789abcdef")
let authorization = try await flow.start()
print("Enter \(authorization.userCode) at \(authorization.verificationURL)")
let result = try await flow.waitForToken(authorization)

let client = GitHubClient(token: result.token)
let me = try await client.authenticatedUser()
let repositories = try await client.allItems(from: client.repositories())
let readme = try await client.fileData(owner: me.login, repository: "notes", path: "README.md")
```

### Editing a branch

```swift
import GitHubWorkspace

let workspace = try await GitHubWorkspace.open(client: client, owner: me.login, repository: "notes")
let entries = try await workspace.entries(in: "docs")       // with .added, .modified, .deleted
try await workspace.write(Data("# Notes\n".utf8), to: "README.md")
try await workspace.move("draft.md", to: "docs/idea.md")
let saved = try await workspace.changeset.encoded()         // keep unpublished work

let result = try await workspace.publish(message: "Update the notes")
// or: .newBranch("notes/update", pullRequest: PullRequestOptions(isDraft: true))
```

Nothing reaches GitHub before `publish`. If the branch moved in the
meantime, the commit is built on its new state; only if someone changed one
of the same files does `publish` throw `GitHubWorkspaceError.conflict(paths:)`
and keep the changes. File modes, such as executables, are kept.

To settle a conflict, move to the branch's current commit and decide for each
file with the common base, your version and the branch's at hand:

```swift
for conflict in try await workspace.update() {
    let merged = merge(conflict.base, conflict.local, conflict.remote)  // your merge or a person's choice
    try await workspace.resolve(conflict, with: merged)
}
```

Nothing is sent until the next `publish`, which reports a new conflict if the
file changed again.

If the commit is on its new branch but the pull request failed, `publish`
throws `PullRequestFailure`. Pass it to `openPullRequest(after:)`, which looks
for the pull request first, so an answer lost on the way doesn't lead to a
second one.

An autosave can hold content older than the workspace's. Read with
`observe(_:)` and save with `write(_:to:expecting:)`: a stale save throws
`WorkspaceVersionConflict` instead of replacing the newer edit. Edits made
while `publish` runs stay pending for the next publish.

`fileData` reads files of any size up to 100 MB: GitHub's contents endpoint
includes content only up to 1 MB, so larger files are read through their blob.

### Issues and milestones

```swift
let milestones = try await client.allItems(
    from: client.milestones(owner: me.login, repository: "notes", state: .open)
)
let issue = try await client.createIssue(owner: me.login, repository: "notes", title: "Add an index")
if let milestone = milestones.first {
    _ = try await client.updateIssue(
        owner: me.login, repository: "notes", number: issue.number,
        GitHubIssueUpdate(milestone: .set(milestone.number))
    )
}
```

Updates send only the fields you set. Lists contain pull requests too; check
`isPullRequest`. The client never repeats a create on its own.
[Examples/IssueReader](Examples/IssueReader) reads all pages of a public
repository.

### Committing on a reviewed state

`publish` accepts changes by others to unrelated files. If your change is only
valid on the exact commit you reviewed, use `commitFiles`:

```swift
let commit = try await client.commitFiles(
    owner: me.login, repository: "notes", branch: "main",
    expectedHeadSHA: reviewedSHA, message: "Update the report",
    changes: [.write(path: "report.md", content: report), .delete(path: "draft.md")]
)
```

If the branch moved, it throws `GitHubCommitError.staleHead` and commits
nothing. After `outcomeUnknown` or a cancellation, read the branch first: the commit may exist.

### Signing in

Device flow needs a client ID from a GitHub App or OAuth app with **Enable
Device Flow** checked. A GitHub App is preferred: it gets fine-grained
permissions (for editing: *Contents: read and write*, *Metadata: read*), only
for the repositories the user installs it on, and needs no scopes. Its tokens
expire after eight hours and come with a refresh token.

`GitHubSession` does all of this for an app: it signs in with device flow,
keeps the token in a `GitHubCredentialStore` (`KeychainCredentialStore` on
Apple platforms, readable after first unlock and never synced) and renews it
five minutes before it expires, once for all concurrent requests. Device
flow tokens renew without a client secret. Pass the session to the client:

```swift
let session = GitHubSession(
    deviceFlow: GitHubDeviceFlow(clientID: "Iv1.0123456789abcdef"),
    store: KeychainCredentialStore(service: "io.github.thorfuchs.CodeDocs.GitHub")
)
let client = GitHubClient(credentials: session)
if try await session.credential() == nil {
    try await session.signIn { authorization in
        await show(authorization.userCode, authorization.verificationURL)
    }
}
```

A personal access token works too: `GitHubClient(token: GitHubToken(pat))`,
or `session.signIn(with:)` to keep it in the store.
For tokens that change, such as one read from the keychain or refreshed
before it expires, implement `GitHubCredentialProvider`; the client asks it
before every request.

### Errors and limits

Unsuccessful responses throw `GitHubError`: `unauthorized`, `forbidden`,
`notFound`, `conflict`, `validationFailed`, `rateLimited` (with the reset time
or `Retry-After`), `http`, `invalidResponse` and `deviceFlow`. Network errors
and cancellation come from the transport unchanged. `client.rateLimit` holds
the latest `x-ratelimit-*` state.

The client sends requests only to its API root. A `Link` header pointing
elsewhere is refused, so the token can't leak to another host.

### GitHub Enterprise Server

```swift
let configuration = GitHubConfiguration(
    apiBaseURL: URL(string: "https://github.example.com/api/v3")!,
    webBaseURL: URL(string: "https://github.example.com")!,
    userAgent: "MyApp"
)
```

## Requirements

Swift 6.4. macOS 15, iOS 18 or Linux. JSON is read and written with
[Swift-JSON](https://github.com/ThorFuchs/Swift-JSON) 1.12 or later, or 2.x.

```swift
.package(url: "https://github.com/ThorFuchs/Swift-GitHub.git", from: "0.2.1")
```

Then depend on `.product(name: "GitHubAPI", package: "Swift-GitHub")` and,
for editing branches, `.product(name: "GitHubWorkspace", package: "Swift-GitHub")`.
Before 1.0, minor versions may change the API. An app that wants to choose the
moment itself can use `.upToNextMinor(from: "0.2.1")`; a package should accept
every version below 1.0.0, so it fits into one graph with the others.

## Development

```sh
swift build
swift test
sh Tools/build-docc.sh            # documentation, warnings are errors
sh Tools/check-versioned-dependencies.sh
```

CI builds and tests on Linux (x86_64, arm64), macOS and the iOS Simulator,
runs the tests under Thread Sanitizer and builds the documentation.

## License

Apache License 2.0. See [LICENSE](LICENSE).
