// SPDX-License-Identifier: Apache-2.0
import Foundation
import GitHubAPI
import Testing
@testable import GitHubWorkspace

/// Edits made while publishing survive it (issue #6).
@Suite("Edits during publishing")
struct PublishPreservationTests {
    static let files = [
        "f.txt": "A",
        "g.txt": "old",
        "run.sh": "#!/bin/sh\n",
    ]

    func makeWorkspace() async throws -> (FakeGitHub, ControlledTransport, GitHubWorkspace) {
        let github = await FakeGitHub(files: Self.files, executables: ["run.sh"])
        let transport = ControlledTransport(github)
        let client = GitHubClient(token: GitHubToken("secret"), transport: transport)
        let workspace = try await GitHubWorkspace.open(client: client, owner: "octo", repository: "notes")
        return (github, transport, workspace)
    }

    func data(_ text: String) -> Data {
        Data(text.utf8)
    }

    func text(_ data: Data) -> String {
        String(decoding: data, as: UTF8.self)
    }

    /// Starts publishing and returns once the first blob upload is held.
    func publishHeld(
        _ workspace: GitHubWorkspace, _ transport: ControlledTransport,
        to target: PublishTarget = .currentBranch
    ) async -> (Task<PublishResult, any Error>, Hold) {
        let hold = await transport.hold(.post, containing: "/git/blobs")
        let task = Task { try await workspace.publish(message: "Publish", to: target) }
        await hold.reached()
        return (task, hold)
    }

    /// Saves and restores the changeset in a new workspace.
    func restore(_ workspace: GitHubWorkspace) async throws -> GitHubWorkspace {
        let saved = try await workspace.changeset.encoded()
        return GitHubWorkspace(client: workspace.client, changeset: try Changeset(encoded: saved))
    }

    @Test("A write to the same file during publishing stays, based on the published content")
    func samePath() async throws {
        let (github, transport, workspace) = try await makeWorkspace()

        try await workspace.write(data("B"), to: "f.txt")
        let (publishing, hold) = await publishHeld(workspace, transport)
        try await workspace.write(data("C"), to: "f.txt")
        await hold.release()
        let first = try await publishing.value

        #expect(await github.files(at: "main")["f.txt"]?.text == "B")
        #expect(text(try await workspace.contents(of: "f.txt")) == "C")
        let published = try #require(await github.item("f.txt", at: "main"))
        let pending = try #require(await workspace.changeset["f.txt"])
        #expect(pending.kind == .write(data("C")))
        #expect(pending.baseBlobSHA == published.sha)
        #expect(pending.baseMode == "100644")
        #expect(await workspace.changeset.baseCommitSHA == first.commitSHA)

        let restored = try await restore(workspace)
        let second = try await restored.publish(message: "Again")
        #expect(await github.files(at: "main")["f.txt"]?.text == "C")
        #expect(await github.commits[second.commitSHA]?.parents == [first.commitSHA])
        #expect(await github.count(.post, containing: "/git/commits") == 2)
        #expect(await restored.changeset.isEmpty)
        await #expect(throws: GitHubWorkspaceError.nothingToPublish) {
            _ = try await restored.publish(message: "Nothing")
        }
    }

    @Test("Discarding a file while it's published leaves it as published")
    func discardDuringPublish() async throws {
        let (github, transport, workspace) = try await makeWorkspace()

        let version = try await workspace.write(data("B"), to: "f.txt", expecting: workspace.version(of: "f.txt"))
        let (publishing, hold) = await publishHeld(workspace, transport)
        let discarded = try await workspace.discardChanges(to: "f.txt", expecting: version)
        await hold.release()
        _ = try await publishing.value

        #expect(await github.files(at: "main")["f.txt"]?.text == "B")
        #expect(await workspace.changeset.isEmpty)
        #expect(text(try await workspace.contents(of: "f.txt")) == "B")
        #expect(try await workspace.version(of: "f.txt") != discarded)
    }

    enum Edit: String, CaseIterable, Sendable {
        case write, delete, move
    }

    @Test("An edit to another file during publishing stays pending", arguments: Edit.allCases)
    func otherPath(edit: Edit) async throws {
        let (github, transport, workspace) = try await makeWorkspace()
        let oldG = try #require(await github.item("g.txt", at: "main"))

        try await workspace.write(data("B"), to: "f.txt")
        let (publishing, hold) = await publishHeld(workspace, transport)
        switch edit {
        case .write: try await workspace.write(data("C"), to: "g.txt")
        case .delete: try await workspace.delete("g.txt")
        case .move: try await workspace.move("g.txt", to: "h.txt")
        }
        await hold.release()
        _ = try await publishing.value

        let committed = await github.files(at: "main")
        #expect(committed["f.txt"]?.text == "B")
        #expect(committed["g.txt"]?.text == "old")
        #expect(committed["h.txt"] == nil)

        let restored = try await restore(workspace)
        let changeset = await restored.changeset
        #expect(changeset["f.txt"] == nil)
        #expect(changeset["g.txt"]?.baseBlobSHA == oldG.sha)
        switch edit {
        case .write:
            #expect(changeset.paths == ["g.txt"])
            #expect(text(try await restored.contents(of: "g.txt")) == "C")
        case .delete:
            #expect(changeset.paths == ["g.txt"])
            #expect(changeset["g.txt"]?.kind == .delete)
        case .move:
            #expect(changeset.paths == ["g.txt", "h.txt"])
            #expect(text(try await restored.contents(of: "h.txt")) == "old")
        }

        _ = try await restored.publish(message: "Tail")
        let after = await github.files(at: "main")
        #expect(after["f.txt"]?.text == "B")
        #expect(after["g.txt"]?.text == (edit == .write ? "C" : nil))
        #expect(after["h.txt"]?.text == (edit == .move ? "old" : nil))
        #expect(await restored.changeset.isEmpty)
    }

    @Test("A remote change to a file edited during publishing surfaces as a conflict")
    func remoteChangeToTail() async throws {
        let (github, transport, workspace) = try await makeWorkspace()

        try await workspace.write(data("B"), to: "f.txt")
        let (publishing, hold) = await publishHeld(workspace, transport)
        try await workspace.write(data("C"), to: "g.txt")
        let version = try await workspace.version(of: "g.txt")
        await github.push(["g.txt": "theirs"])
        await hold.release()
        _ = try await publishing.value

        #expect(await github.files(at: "main")["g.txt"]?.text == "theirs")
        #expect(text(try await workspace.contents(of: "g.txt")) == "C")
        // The base moved under the draft, so observers read it again.
        await #expect(throws: WorkspaceVersionConflict.self) {
            try await workspace.write(data("D"), to: "g.txt", expecting: version)
        }
        let restored = try await restore(workspace)
        await #expect(throws: GitHubWorkspaceError.conflict(paths: ["g.txt"])) {
            _ = try await restored.publish(message: "Mine")
        }
        #expect(await github.files(at: "main")["g.txt"]?.text == "theirs")
        #expect(text(try await restored.contents(of: "g.txt")) == "C")
    }

    @Test("A second publish waits and publishes only what the first didn't")
    func simultaneous() async throws {
        let (github, transport, workspace) = try await makeWorkspace()

        try await workspace.write(data("B"), to: "f.txt")
        let (first, hold) = await publishHeld(workspace, transport)
        try await workspace.write(data("C"), to: "f.txt")
        let second = Task { try await workspace.publish(message: "Second") }
        await hold.release()

        let one = try await first.value
        let two = try await second.value
        #expect(await github.commits[two.commitSHA]?.parents == [one.commitSHA])
        #expect(await github.files(at: "main")["f.txt"]?.text == "C")
        #expect(await github.count(.post, containing: "/git/commits") == 2)
        #expect(await github.count(.post, containing: "/git/blobs") == 2)
        #expect(await workspace.changeset.isEmpty)
        #expect(await workspace.changeset.baseCommitSHA == two.commitSHA)
    }

    @Test("Cancelling before the branch moves keeps everything")
    func cancellation() async throws {
        let (github, transport, workspace) = try await makeWorkspace()
        let main = await github.refs["main"]

        try await workspace.write(data("B"), to: "f.txt")
        let (publishing, hold) = await publishHeld(workspace, transport)
        try await workspace.write(data("C"), to: "g.txt")
        publishing.cancel()
        await hold.release()

        await #expect(throws: CancellationError.self) { _ = try await publishing.value }
        #expect(await github.refs["main"] == main)
        #expect(await github.count(.patch, containing: "/git/refs") == 0)
        #expect(await workspace.changeset.paths == ["f.txt", "g.txt"])
        #expect(await workspace.changeset.baseCommitSHA == main)

        _ = try await workspace.publish(message: "Now")
        #expect(await github.files(at: "main")["f.txt"]?.text == "B")
        #expect(await workspace.changeset.isEmpty)
    }

    @Test("A failed upload keeps everything")
    func uploadFailure() async throws {
        let (github, transport, workspace) = try await makeWorkspace()
        let main = await github.refs["main"]

        try await workspace.write(data("B"), to: "f.txt")
        await transport.fail(.post, containing: "/git/blobs")
        await #expect(throws: ControlledTransport.Failure.self) {
            _ = try await workspace.publish(message: "Fails")
        }
        #expect(await github.refs["main"] == main)
        #expect(await workspace.changeset.paths == ["f.txt"])

        _ = try await workspace.publish(message: "Works")
        #expect(await github.files(at: "main")["f.txt"]?.text == "B")
        #expect(await github.count(.post, containing: "/git/commits") == 1)
    }

    @Test("Edits survive when the branch moves during publishing")
    func refMovement() async throws {
        let (github, transport, workspace) = try await makeWorkspace()

        try await workspace.write(data("B"), to: "f.txt")
        await github.interjectBeforeNextUpdate(["README.md": "Theirs\n"])
        let (publishing, hold) = await publishHeld(workspace, transport)
        try await workspace.write(data("C"), to: "f.txt")
        await hold.release()
        let result = try await publishing.value

        #expect(await github.refs["main"] == result.commitSHA)
        #expect(await github.count(.patch, containing: "/git/refs/heads/main") == 2)
        let files = await github.files(at: "main")
        #expect(files["README.md"]?.text == "Theirs\n")
        #expect(files["f.txt"]?.text == "B")
        #expect(await workspace.changeset["f.txt"]?.baseBlobSHA == (await github.item("f.txt", at: "main"))?.sha)

        _ = try await workspace.publish(message: "C")
        #expect(await github.files(at: "main")["f.txt"]?.text == "C")
    }

    @Test("Publishing to a new branch moves the remaining edits to it")
    func newBranch() async throws {
        let (github, transport, workspace) = try await makeWorkspace()
        let main = await github.refs["main"]

        try await workspace.write(data("B"), to: "f.txt")
        let (publishing, hold) = await publishHeld(
            workspace, transport, to: .newBranch("feature", pullRequest: PullRequestOptions())
        )
        try await workspace.write(data("C"), to: "g.txt")
        await hold.release()
        let result = try await publishing.value

        #expect(result.branch == "feature")
        #expect(result.pullRequest?.number == 1)
        #expect(await github.refs["main"] == main)
        #expect(await github.files(at: "feature")["f.txt"]?.text == "B")
        #expect(await workspace.location.branch == "feature")
        #expect(await workspace.changeset.paths == ["g.txt"])

        _ = try await workspace.publish(message: "More")
        #expect(await github.files(at: "feature")["g.txt"]?.text == "C")
        #expect(await github.refs["main"] == main)
        #expect(await github.pullRequests.count == 1)
    }

    @Test("A failed pull request reports the published commit and keeps the remaining edits")
    func pullRequestFailure() async throws {
        let (github, transport, workspace) = try await makeWorkspace()

        try await workspace.write(data("B"), to: "f.txt")
        await transport.fail(.post, containing: "/pulls")
        let (publishing, hold) = await publishHeld(
            workspace, transport, to: .newBranch("feature", pullRequest: PullRequestOptions())
        )
        try await workspace.write(data("C"), to: "g.txt")
        await hold.release()

        let failure = await #expect(throws: PullRequestFailure.self) { _ = try await publishing.value }
        #expect(failure?.published.branch == "feature")
        #expect(failure?.published.commitSHA == (await github.refs["feature"]))
        #expect(failure?.baseBranch == "main")
        #expect(failure?.error is ControlledTransport.Failure)
        #expect(await workspace.location.branch == "feature")
        #expect(await workspace.changeset.paths == ["g.txt"])
        #expect(await github.count(.post, containing: "/git/commits") == 1)
        #expect(await github.count(.post, containing: "/git/refs") == 1)

        // Only the remaining edit is published again.
        _ = try await workspace.publish(message: "More")
        #expect(await github.count(.post, containing: "/git/commits") == 2)
        let files = await github.files(at: "feature")
        #expect(files["f.txt"]?.text == "B")
        #expect(files["g.txt"]?.text == "C")
    }
}
