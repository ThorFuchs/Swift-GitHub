# Working with issues and milestones

List, create and change a repository's issues and milestones.

## Overview

Issues and milestones have two identifiers. The `id` is unique across GitHub;
the `number` counts within the repository. Every method takes the number.

### List all issues

GitHub lists pull requests among the issues. A page can hold nothing but pull
requests and still have a next page, so follow the pages to the end and skip
them:

```swift
var page: GitHubPage<GitHubIssue>? = try await client.issues(
    owner: "ThorFuchs", repository: "Swift-GitHub", state: .all
)
while let current = page {
    for issue in current.items where !issue.isPullRequest {
        print(issue.number, issue.title)
    }
    page = try await client.nextPage(after: current)
}
```

You have the complete list only when the loop ends normally. After an error or
a cancellation, treat what you collected as partial.
``GitHubClient/allItems(from:limit:)`` stops at its limit without an error, 1,000
items by default, and pull requests count towards it.

### Move an issue to a milestone

Get the milestone's number from the list, then set it on the issue. Only the
fields in the update are sent, so the issue's title, text, labels and
assignees stay as they are.

```swift
let milestones = try await client.allItems(
    from: client.milestones(owner: owner, repository: repository, state: .open)
)
if let milestone = milestones.first(where: { $0.title == "v1.0" }) {
    let issue = try await client.updateIssue(
        owner: owner, repository: repository, number: 11,
        GitHubIssueUpdate(milestone: .set(milestone.number))
    )
    if issue.milestone?.number != milestone.number {
        // GitHub ignored the change: the token has no push access.
    }
}
```

`GitHubIssueUpdate(milestone: .clear)` removes the issue from its milestone.

### Close a milestone or change its due date

```swift
_ = try await client.updateMilestone(
    owner: owner, repository: repository, number: 4, GitHubMilestoneUpdate(state: .closed)
)
```

Due dates are sent in UTC. GitHub decides what it stores, so use
``GitHubMilestone/dueOn`` of the result instead of the date you sent.

### When no answer arrives

A returned value means GitHub confirmed the change. The client sends every
request once and never repeats a create on its own.

- For the statuses 401, 403, 404, 410, 422 and 429, GitHub refused the
  request.
- A transport error, a cancellation, a 5xx status or
  ``GitHubError/invalidResponse(_:)`` leaves the outcome open: GitHub may have
  made the change before the answer was lost.

Look before you create again. List with `state: .all` and compare the title
and text, or read the issue or milestone again after an update. Titles of
issues aren't unique, so let the user decide if a match is unclear.

## Topics

### Issues

- ``GitHubClient/issues(owner:repository:state:milestone:perPage:)``
- ``GitHubClient/issue(owner:repository:number:)``
- ``GitHubClient/createIssue(owner:repository:title:body:milestone:)``
- ``GitHubClient/updateIssue(owner:repository:number:_:)``

### Milestones

- ``GitHubClient/milestones(owner:repository:state:perPage:)``
- ``GitHubClient/milestone(owner:repository:number:)``
- ``GitHubClient/createMilestone(owner:repository:title:description:dueOn:)``
- ``GitHubClient/updateMilestone(owner:repository:number:_:)``
