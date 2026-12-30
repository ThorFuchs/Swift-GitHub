// SPDX-License-Identifier: Apache-2.0
// Reads a synthetic discussion, posts a comment whose answer gets lost and
// looks for it. Nothing leaves this process. Exits with 1 if a step differs
// from what's expected.
// Usage: swift run IssueComments
import Foundation
import GitHubAPI

/// What is known about a comment after its answer was lost.
enum Readback {
    /// One new comment with the own account and the marker.
    case found(GitHubIssueComment)
    /// Nothing clear. The comment may exist or may still appear.
    case unresolved(reason: String)
}

/// Reads at most `maximumPages` pages. `isComplete` tells if that was all.
func discussion(
    _ client: GitHubClient, maximumPages: Int
) async throws -> (comments: [Int64: GitHubIssueComment], isComplete: Bool) {
    var comments: [Int64: GitHubIssueComment] = [:]
    var page: GitHubPage<GitHubIssueComment>? = try await client.issueComments(
        owner: "octocat", repository: "Hello-World", number: 7
    )
    var pagesLeft = maximumPages
    while let current = page, pagesLeft > 0 {
        for comment in current.items { comments[comment.id] = comment }
        pagesLeft -= 1
        guard current.hasNextPage, pagesLeft > 0 else {
            return (comments, !current.hasNextPage)
        }
        page = try await client.nextPage(after: current)
    }
    return (comments, page == nil)
}

/// Looks once for a comment. It never posts.
func readBack(
    _ client: GitHubClient, marker: String, knownIDs: Set<Int64>, authorID: Int64
) async throws -> Readback {
    let (comments, isComplete) = try await discussion(client, maximumPages: 10)
    let candidates = comments.values.filter { comment in
        !knownIDs.contains(comment.id) && comment.author?.id == authorID
            && comment.belongs(toIssue: 7, owner: "octocat", repository: "Hello-World")
            && comment.body?.contains(marker) == true
    }
    if candidates.count == 1 { return .found(candidates[0]) }
    if candidates.count > 1 { return .unresolved(reason: "several comments have the marker") }
    return .unresolved(reason: isComplete ? "no comment has the marker" : "not all pages were read")
}

func check(_ condition: Bool, _ step: String) {
    print(condition ? "ok      " : "FAILED  ", step)
    if !condition { exit(1) }
}

let gitHub = ScriptedGitHub()
let client = GitHubClient(token: nil, transport: gitHub)
let me = try await client.authenticatedUser()

let before = try await discussion(client, maximumPages: 10)
check(before.isComplete && before.comments.keys.sorted() == [5_001, 5_002, 5_003], "read all pages, repeated IDs once")
check(before.comments[5_002]?.author == nil, "a comment without an author")

let deliveries: [(ScriptedGitHub.Delivery, String)] = [
    (.answerLost, "the answer was lost, the comment exists"),
    (.requestLost, "the request was lost, the outcome stays unresolved"),
    (.requestLostAndCopied, "the same text without the marker proves nothing"),
]
for (delivery, step) in deliveries {
    await gitHub.setDelivery(delivery)
    let knownIDs = Set(try await discussion(client, maximumPages: 10).comments.keys)
    let postsBefore = await gitHub.posts
    let marker = "<!-- request \(UUID().uuidString) -->"
    do {
        _ = try await client.createIssueComment(
            owner: "octocat", repository: "Hello-World", number: 7, body: "The build passes.\n\n" + marker
        )
        check(false, "the script loses every answer")
    } catch is URLError {
        let result = try await readBack(client, marker: marker, knownIDs: knownIDs, authorID: me.id)
        switch (delivery, result) {
        case (.answerLost, .found(let comment)):
            let same = try await client.issueComment(owner: "octocat", repository: "Hello-World", id: comment.id)
            check(same == comment, step)
        case (.requestLost, .unresolved), (.requestLostAndCopied, .unresolved):
            check(true, step)
        default:
            check(false, step)
        }
    }
    let posts = await gitHub.posts
    check(posts == postsBefore + 1, "posted once")
}
print("Complete")
