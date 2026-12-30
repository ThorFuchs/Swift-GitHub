# Reading and writing issue comments

Read the whole discussion of an issue and add a comment to it.

## Overview

A ``GitHubIssueComment`` is a comment in the discussion of an issue or a pull
request. Comments on a pull request's diff and the texts of its reviews are
different resources that these methods don't return.

An issue has a `number` in its repository; a comment has an `id`. Lists and
creates take the issue's number, a lookup takes the comment's ID.

### Read the discussion

GitHub lists comments in ascending order of their IDs. A page can be shorter
than you asked for and still have a next page, so only a missing next page ends
the list:

```swift
var comments: [Int64: GitHubIssueComment] = [:]
var page: GitHubPage<GitHubIssueComment>? = try await client.issueComments(
    owner: "octocat", repository: "Hello-World", number: 7
)
while let current = page {
    for comment in current.items {
        comments[comment.id] = comment
    }
    page = try await client.nextPage(after: current)
}
let discussion = comments.values.sorted { $0.id < $1.id }
```

The pages are separate requests, not a snapshot. While you read:

- a comment can be edited after you read it, so you hold the older text;
- a deletion moves later comments forward, so one can slip past between two
  pages;
- a comment can come twice. The dictionary keeps the later reading.

If you need to know that nothing changed, read again and compare the IDs and
``GitHubIssueComment/updatedAt``. Even two equal readings don't rule out a
change after the second.

You have reached the end only when the loop ends normally. After an error or a
cancellation, treat what you collected as partial.
``GitHubClient/allItems(from:limit:)`` stops at its limit without an error.

### Look a comment up

A lookup finds a comment by its ID, whichever issue it belongs to. Check the
issue before you rely on it:

```swift
let comment = try await client.issueComment(owner: "octocat", repository: "Hello-World", id: 5001)
guard comment.belongs(toIssue: 7, owner: "octocat", repository: "Hello-World") else {
    return // The comment is from another issue.
}
let author = comment.author?.login ?? "unknown"
```

``GitHubError/notFound(message:)`` means that the comment was deleted, never
existed or isn't visible to the token. GitHub doesn't tell these apart.

### Write a comment

```swift
let comment = try await client.createIssueComment(
    owner: "octocat", repository: "Hello-World", number: 7, body: "The build passes."
)
print(comment.id, comment.htmlURL)
```

A returned value means that GitHub confirmed the comment. The client sends the
request once and never repeats it.

### When no answer arrives

For the statuses 401, 403, 404, 410, 422 and 429, GitHub refused the comment. A
transport error, a cancellation, a 5xx status or
``GitHubError/invalidResponse(_:)`` leaves the outcome open: the comment may
exist, or may still appear. Don't send it again before you have looked.

Prepare for that before you write. Remember the IDs that already exist as
`knownIDs`, your account from ``GitHubClient/authenticatedUser()`` as `me`, and put
a marker in the text that occurs nowhere else:

```swift
let marker = "<!-- request \(UUID().uuidString) -->"
let text = "The build passes.\n\n" + marker
```

Then look a limited number of times, over a limited number of pages:

```swift
var candidates: [GitHubIssueComment] = []
var page: GitHubPage<GitHubIssueComment>? = try await client.issueComments(
    owner: "octocat", repository: "Hello-World", number: 7
)
var pagesLeft = 10
while let current = page, pagesLeft > 0 {
    candidates += current.items.filter {
        !knownIDs.contains($0.id) && $0.author?.id == me.id && $0.body?.contains(marker) == true
    }
    page = try await client.nextPage(after: current)
    pagesLeft -= 1
}
let sawEverything = page == nil
```

What the result tells you:

- **One new comment with your account and your marker** is very likely yours.
  Keep its ID and go on with that.
- **The same text without a marker** proves nothing. You, another program with
  the same account or someone else may have written it.
- **No match** doesn't prove a failure. The comment can appear later, or it was
  edited or deleted. If `sawEverything` is `false`, it may be on a page you
  didn't read.
- **Several matches**, or a match without an author, stay unclear.

Keep an unclear outcome as unclear and let a person decide. GitHub has no
request key for comments, so neither the client nor a marker can guarantee that
a comment is written exactly once.

The package in `Examples/IssueComments` runs these steps against a scripted
``HTTPTransport``, without a network or a token.

## Topics

### Comments

- ``GitHubIssueComment``
- ``GitHubClient/issueComments(owner:repository:number:since:perPage:)``
- ``GitHubClient/issueComment(owner:repository:id:)``
- ``GitHubClient/createIssueComment(owner:repository:number:body:)``
