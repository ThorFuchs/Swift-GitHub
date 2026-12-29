// SPDX-License-Identifier: Apache-2.0
import Foundation
import GitHubAPI
import Testing
@testable import GitHubWorkspace

/// Opening the pull request after its branch was published without one.
@Suite("Pull request recovery")
struct PullRequestRecoveryTests {
    static let options = PullRequestOptions(body: "Please review", isDraft: true)

    func makeWorkspace() async throws -> (FakeGitHub, ControlledTransport, GitHubWorkspace) {
        let github = await FakeGitHub(files: ["f.txt": "A"])
        let transport = ControlledTransport(github)
        let client = GitHubClient(token: GitHubToken("secret"), transport: transport)
        let workspace = try await GitHubWorkspace.open(client: client, owner: "octo", repository: "notes")
        try await workspace.write(Data("B".utf8), to: "f.txt")
        return (github, transport, workspace)
    }

    /// Publishes to a new branch, expecting the pull request to fail.
    func failure(_ workspace: GitHubWorkspace) async throws -> PullRequestFailure {
        try #require(await #expect(throws: PullRequestFailure.self) {
            _ = try await workspace.publish(
                message: "Change f\n\nDetails.", to: .newBranch("feature", pullRequest: Self.options)
            )
        })
    }

    @Test("Opens the missing pull request with its options and without another commit")
    func opensMissing() async throws {
        let (github, transport, workspace) = try await makeWorkspace()
        await transport.fail(.post, containing: "/pulls")
        let failure = try await failure(workspace)
        #expect(failure.options == PullRequestOptions(title: "Change f", body: "Please review", isDraft: true))
        try await workspace.write(Data("C".utf8), to: "f.txt")

        // A failed lookup opens nothing, and the failure stays usable.
        await transport.fail(.get, containing: "/pulls")
        await #expect(throws: ControlledTransport.Failure.self) {
            _ = try await workspace.openPullRequest(after: failure)
        }
        #expect(await github.pullRequests.isEmpty)

        let result = try await workspace.openPullRequest(after: failure)
        #expect(result.commitSHA == failure.published.commitSHA)
        #expect(result.branch == "feature")
        #expect(result.pullRequest?.number == 1)
        let opened = try #require(await github.pullRequests.first)
        #expect(opened.title == "Change f")
        #expect(opened.head == "feature")
        #expect(opened.base == "main")
        #expect(opened.body == "Please review")
        #expect(opened.draft)
        #expect(await github.count(.post, containing: "/git/commits") == 1)
        #expect(await workspace.changeset.paths == ["f.txt"])
    }

    @Test("Finds the pull request when only its answer was lost", arguments: [false, true])
    func lostAnswer(closedMeanwhile: Bool) async throws {
        let (github, transport, workspace) = try await makeWorkspace()
        await transport.loseAnswer(.post, containing: "/pulls")
        let failure = try await failure(workspace)
        if closedMeanwhile { await github.closePullRequest(1) }

        let result = try await workspace.openPullRequest(after: failure)
        #expect(result.pullRequest?.number == 1)
        #expect(result.pullRequest?.state == (closedMeanwhile ? "closed" : "open"))
        #expect(await github.pullRequests.count == 1)
        #expect(await github.count(.post, containing: "/pulls") == 1)
    }

    @Test("Ignores others' pull requests and an old one from a branch of the same name")
    func unrelated() async throws {
        let (github, transport, workspace) = try await makeWorkspace()
        let old = try #require(await github.refs["main"])
        for branch in ["feature", "other"] {
            await github.setBranch(branch, to: old)
            await github.openPullRequest(head: branch)
        }
        await github.closePullRequest(1)
        await github.setBranch("feature", to: nil)
        await transport.fail(.post, containing: "/pulls")
        let failure = try await failure(workspace)

        let result = try await workspace.openPullRequest(after: failure)
        #expect(result.pullRequest?.number == 3)
        #expect(await github.pullRequests.count == 3)
    }

    @Test("Returns the pull request that appears between lookup and creation")
    func race() async throws {
        let (github, transport, workspace) = try await makeWorkspace()
        await transport.fail(.post, containing: "/pulls")
        let failure = try await failure(workspace)

        let hold = await transport.hold(.post, containing: "/pulls")
        let opening = Task { try await workspace.openPullRequest(after: failure) }
        await hold.reached()
        await github.openPullRequest(head: "feature")
        await hold.release()

        #expect(try await opening.value.pullRequest?.title == "Elsewhere")
        #expect(await github.pullRequests.count == 1)
    }

    @Test("Passes a refusal on when there's no pull request")
    func refusal() async throws {
        let (github, transport, workspace) = try await makeWorkspace()
        await transport.fail(.post, containing: "/pulls")
        var failure = try await failure(workspace)
        failure.baseBranch = "feature"
        await github.refusePullRequests()

        await #expect(throws: GitHubError.validationFailed(message: "Invalid request")) {
            _ = try await workspace.openPullRequest(after: failure)
        }
        #expect(await github.pullRequests.isEmpty)
    }

    @Test("Takes the title from the commit if the failure has none, also after reopening")
    func reopened() async throws {
        let (github, transport, workspace) = try await makeWorkspace()
        await transport.fail(.post, containing: "/pulls")
        let original = try await failure(workspace)

        let reopened = GitHubWorkspace(client: workspace.client, changeset: await workspace.changeset)
        let rebuilt = PullRequestFailure(
            published: original.published, baseBranch: original.baseBranch, error: original.error
        )
        _ = try await reopened.openPullRequest(after: rebuilt)
        #expect(await github.pullRequests.first?.title == "Change f")
    }
}
