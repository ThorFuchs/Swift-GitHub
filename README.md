# Swift-GitHub

Edit GitHub repositories from Swift through the REST API, without Git or a
local clone. Built for [CodeDocs](https://github.com/ThorFuchs/CodeDocs), usable
by any app on macOS, iOS and Linux.

> Early development. The API may change until 1.0.

## Products

| Product | Contents |
| --- | --- |
| `GitHubAPI` | REST client, device flow sign-in, errors, rate limits, pages; accounts, repositories, branches, contents, trees and blobs |

Planned: `GitHubWorkspace`, which collects edits to several files as
unpublished changes and publishes them as one commit (blobs, tree, commit,
ref update), rebasing onto a branch that moved and reporting real conflicts.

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

`fileData` reads files of any size up to 100 MB: GitHub's contents endpoint
includes content only up to 1 MB, so larger files are read through their blob.

### Signing in

Device flow needs a client ID from a GitHub App or OAuth app with **Enable
Device Flow** checked. A GitHub App is preferred: it gets fine-grained
permissions (for editing: *Contents: read and write*, *Metadata: read*), only
for the repositories the user installs it on, and needs no scopes. Its tokens
expire after eight hours and come with a refresh token.

A personal access token works too: `GitHubClient(token: GitHubToken(pat))`.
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
[Swift-JSON](https://github.com/ThorFuchs/Swift-JSON) 1.12 or later.

```swift
.package(url: "https://github.com/ThorFuchs/Swift-GitHub.git", branch: "main")
```

Use a version requirement once 0.1.0 is tagged.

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
