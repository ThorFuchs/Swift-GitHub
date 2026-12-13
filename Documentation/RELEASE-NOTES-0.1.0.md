# Swift-GitHub 0.1.0

First release: edit GitHub repositories from Swift through the REST API,
without Git or a local clone. macOS 15, iOS 18 and Linux; Swift 6.4.

## GitHubAPI

- `GitHubClient`, an actor for the REST API: GitHub's required headers, a
  token from a `GitHubCredentialProvider` before every request, GitHub
  Enterprise Server API roots, `GitHubError` for every unsuccessful response
  including rate limits, and `Link` pagination that never sends the token
  outside the API root.
- Endpoints for the signed-in account, repositories (list, read, create),
  branches, contents and file data of any size up to 100 MB, Git data
  (references, commits, trees, blobs) and pull requests.
- Sign-in: `GitHubDeviceFlow` for GitHub Apps and OAuth apps, with token
  renewal; `GitHubSession` keeps the credential in the keychain
  (`KeychainCredentialStore`) or in memory and renews it before it expires.

## GitHubWorkspace

- `GitHubWorkspace` edits a branch without a clone: list directories and
  read files with unpublished changes, write, delete and move files, and
  publish everything as one commit on the branch or on a new branch with a
  pull request.
- A branch that moved meanwhile is built upon; changes by others to the same
  files are reported as `conflict(paths:)` and the edits are kept.
- `Changeset` is `Codable`, so unpublished work survives relaunches.

## Requirements

Swift-JSON 1.12 or later.
