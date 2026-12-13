# Changelog

## Unreleased

- **`GitHubAPI` module.** `GitHubClient`, an actor for the GitHub REST API:
  - sends GitHub's required headers and the token from a
    `GitHubCredentialProvider`, asked before every request;
  - maps unsuccessful responses to `GitHubError`, including primary and
    secondary rate limits, and records the latest `GitHubRateLimit`;
  - follows `Link` headers with `nextPage(after:)` and `allItems(from:limit:)`,
    and refuses URLs outside its API root so the token never leaves it;
  - supports GitHub Enterprise Server API roots.
- Endpoints: `authenticatedUser()`, `repositories(sort:perPage:)`,
  `repository(owner:name:)`, `branches(owner:repository:perPage:)`,
  `createRepository(name:description:isPrivate:initializeWithReadme:)`,
  `contents(owner:repository:path:ref:)`, `fileData(owner:repository:path:ref:)`
  (any size up to 100 MB), `tree(owner:repository:sha:recursive:)` and
  `blob(owner:repository:sha:)`; `send(_:path:query:body:)` for the rest.
- `GitHubDeviceFlow` signs users in with OAuth device flow for GitHub Apps and
  OAuth apps, honouring `slow_down` and expiry.
- `HTTPTransport` with `URLSessionTransport` as the default.
- JSON through Swift-JSON 1.12.
