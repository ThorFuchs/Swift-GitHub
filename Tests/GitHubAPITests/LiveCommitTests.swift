// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
import GitHubAPI

private let environment = ProcessInfo.processInfo.environment

/// Runs only when both variables are set. See `Documentation/LIVE-COMMIT-TEST.md`.
@Suite("Live commits", .enabled(if: environment["SWIFT_GITHUB_LIVE_REPOSITORY"] != nil && environment["SWIFT_GITHUB_LIVE_TOKEN"] != nil))
struct LiveCommitTests {
    @Test("Lets one of two writers win on a disposable branch", .timeLimit(.minutes(2)))
    func twoWriters() async throws {
        let parts = try #require(environment["SWIFT_GITHUB_LIVE_REPOSITORY"]).split(separator: "/").map(String.init)
        try #require(parts.count == 2, "Expected OWNER/NAME")
        let (owner, name) = (parts[0], parts[1])
        let client = GitHubClient(token: GitHubToken(try #require(environment["SWIFT_GITHUB_LIVE_TOKEN"])))

        let base = try #require(try await client.repository(owner: owner, name: name).defaultBranch)
        let head = try await client.branchReference(owner: owner, repository: name, branch: base).objectSHA
        let branch = "swift-github-live-\(UUID().uuidString.lowercased())"
        _ = try await client.createBranch(owner: owner, repository: name, branch: branch, commitSHA: head)

        let results = await withTaskGroup(of: Result<GitHubBranchCommit, any Error>.self) { group in
            for writer in ["a", "b"] {
                group.addTask {
                    do {
                        return .success(try await client.commitFiles(
                            owner: owner, repository: name, branch: branch, expectedHeadSHA: head,
                            message: "Live test \(writer)",
                            changes: [.write(path: "live-\(writer).txt", content: Data(writer.utf8))]
                        ))
                    } catch { return .failure(error) }
                }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }
        let final = try? await client.branchReference(owner: owner, repository: name, branch: branch).objectSHA
        // Delete the disposable branch before checking anything.
        _ = try await client.send(.delete, path: "/repos/\(owner)/\(name)/git/refs/heads/\(branch)")

        let commits = results.compactMap { try? $0.get() }
        #expect(commits.count == 1)
        #expect(commits.first?.sha == final)
        for case .failure(let error) in results {
            guard case GitHubCommitError.staleHead = error else { Issue.record(error); continue }
        }
    }
}
