// SPDX-License-Identifier: Apache-2.0
// Saves a synthetic page together with the index of its links, while others
// change the branch and after an answer got lost. Nothing leaves this process.
// Exits with 1 if a step differs from what's expected.
// Usage: swift run TwoFileRevision
import Foundation
import GitHubAPI

/// Two files that are only valid together.
struct Pair: Equatable {
    var page: Data
    var links: Data
}

/// What reading back can show. None of the cases says who committed.
enum Inspection: Equatable {
    /// The branch hasn't moved. The request may still be under way.
    case unmoved
    /// The commit on top of the reviewed one has both files as intended.
    case pair(sha: String)
    /// The commit on top of the reviewed one has another page or index.
    case otherContent(sha: String)
    /// No commit directly on top of the reviewed one was found.
    case unresolved
}

func head(_ client: GitHubClient) async throws -> String {
    try await client.branchReference(owner: "octocat", repository: "Hello-World", branch: "main").objectSHA
}

/// Reads both files at a commit. A branch name could mix two commits.
func pair(_ client: GitHubClient, at sha: String) async throws -> Pair {
    let page = try await client.fileData(owner: "octocat", repository: "Hello-World", path: "page.json", ref: sha)
    let links = try await client.fileData(owner: "octocat", repository: "Hello-World", path: "links.json", ref: sha)
    guard let page = page.content, let links = links.content else { throw GitHubError.invalidResponse("No content") }
    return Pair(page: page, links: links)
}

func save(_ client: GitHubClient, _ pair: Pair, reviewed: String) async throws -> GitHubBranchCommit {
    try await client.commitFiles(
        owner: "octocat", repository: "Hello-World", branch: "main",
        expectedHeadSHA: reviewed, message: "Add a link",
        changes: [.write(path: "page.json", content: pair.page), .write(path: "links.json", content: pair.links)]
    )
}

/// Looks once for the pair on top of the reviewed commit. It never writes.
func inspect(_ client: GitHubClient, _ intended: Pair, reviewed: String, maximumCommits: Int = 5) async throws -> Inspection {
    var sha = try await head(client)
    if sha == reviewed { return .unmoved }
    for _ in 0..<maximumCommits {
        let candidate = try await client.commit(owner: "octocat", repository: "Hello-World", sha: sha)
        if candidate.parentSHAs == [reviewed] {
            return try await pair(client, at: sha) == intended ? .pair(sha: sha) : .otherContent(sha: sha)
        }
        guard let parent = candidate.parentSHAs.first, parent != reviewed else { break }
        sha = parent
    }
    return .unresolved
}

func check(_ condition: Bool, _ step: String) {
    print(condition ? "ok      " : "FAILED  ", step)
    if !condition { exit(1) }
}

let old = Pair(page: Data(#"{"body":[{"text":"Grüße"}]}"#.utf8), links: Data("[]".utf8))
let new = Pair(page: Data(#"{"body":[{"text":"Grüße","link":"b"}]}"#.utf8), links: Data(#"["b"]"#.utf8))
let theirLinks = Data(#"["c"]"#.utf8)

let gitHub = ScriptedGitHub(files: ["page.json": old.page, "links.json": old.links])
let client = GitHubClient(token: nil, transport: gitHub)

let first = try await head(client)
await gitHub.pushAfterNextFile(["links.json": theirLinks])
let pinned = try await pair(client, at: first)
check(pinned == old, "both files come from one commit though the branch moved between the reads")

do {
    _ = try await save(client, new, reviewed: first)
    check(false, "the index changed, so the save must fail")
} catch GitHubCommitError.staleHead {
    let current = try await pair(client, at: head(client))
    check(current == Pair(page: old.page, links: theirLinks), "a change to the index alone stops the save of both files")
}

let reviewed = try await head(client)
await gitHub.loseAnswers()
do {
    _ = try await save(client, new, reviewed: reviewed)
    check(false, "the script loses the answer")
} catch GitHubCommitError.outcomeUnknown {
    let saved = try await head(client)
    await gitHub.push(["links.json": theirLinks])
    let result = try await inspect(client, new, reviewed: reviewed)
    check(result == .pair(sha: saved), "the answer was lost, the pair is in one commit below the head")
}
let writes = await gitHub.writes
check(writes == 2, "one write for each save, none repeated")
print("Complete")
