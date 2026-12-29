// SPDX-License-Identifier: Apache-2.0
import Foundation
import GitHubAPI
import Testing
@testable import GitHubWorkspace

/// Updating to the branch's current commit and resolving conflicts.
@Suite("Conflict resolution")
struct ConflictResolutionTests {
    static let files = [
        "f.txt": "A",
        "g.txt": "old",
        "run.sh": "#!/bin/sh\n",
        "docs/guide.md": "Guide\n",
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

    func text(_ data: Data?) -> String? {
        data.map { String(decoding: $0, as: UTF8.self) }
    }

    enum Edit: String, CaseIterable, Sendable {
        case write, conditionalWrite, delete
    }

    @Test("Editing a conflicting file again doesn't hide the conflict", arguments: Edit.allCases)
    func laterEditKeepsConflict(edit: Edit) async throws {
        let (github, transport, workspace) = try await makeWorkspace()

        // g.txt is edited here and on the branch while f.txt is published.
        try await workspace.write(data("B"), to: "f.txt")
        let hold = await transport.hold(.post, containing: "/git/blobs")
        let publishing = Task { try await workspace.publish(message: "Publish") }
        await hold.reached()
        try await workspace.write(data("mine"), to: "g.txt")
        await github.push(["g.txt": "theirs"])
        await hold.release()
        _ = try await publishing.value

        switch edit {
        case .write:
            try await workspace.write(data("mine 2"), to: "g.txt")
        case .conditionalWrite:
            let file = try await workspace.observe("g.txt")
            try await workspace.write(data("mine 2"), to: "g.txt", expecting: file.version)
        case .delete:
            try await workspace.delete("g.txt")
        }

        await #expect(throws: GitHubWorkspaceError.conflict(paths: ["g.txt"])) {
            _ = try await workspace.publish(message: "Mine")
        }
        #expect(await github.files(at: "main")["g.txt"]?.text == "theirs")
    }

    @Test("A moved executable stays executable when it's edited again")
    func movedModeSurvivesEdit() async throws {
        let (github, _, workspace) = try await makeWorkspace()

        try await workspace.move("run.sh", to: "bin/run.sh")
        try await workspace.write(data("#!/bin/bash\n"), to: "bin/run.sh")
        _ = try await workspace.publish(message: "Move")

        #expect(await github.files(at: "main")["bin/run.sh"]?.mode == "100755")
    }

    // MARK: - Updating

    @Test("Updating without overlapping changes keeps the edits and shows the branch's files")
    func updateWithoutConflict() async throws {
        let (github, _, workspace) = try await makeWorkspace()

        try await workspace.write(data("mine"), to: "f.txt")
        let version = try await workspace.version(of: "g.txt")
        let head = await github.push(["g.txt": "theirs"])

        #expect(try await workspace.update() == [])
        #expect(await workspace.changeset.baseCommitSHA == head)
        #expect(await workspace.changeset.paths == ["f.txt"])
        #expect(text(try await workspace.contents(of: "g.txt")) == "theirs")
        #expect(try await workspace.version(of: "g.txt") != version)

        // Already current: nothing changes, not even the versions.
        let current = try await workspace.version(of: "g.txt")
        #expect(try await workspace.update() == [])
        #expect(try await workspace.version(of: "g.txt") == current)
        #expect(await github.requests.allSatisfy { $0.method == .get })
    }

    @Test("A merged file is published on the branch's version")
    func mergeAndPublish() async throws {
        let (github, _, workspace) = try await makeWorkspace()

        try await workspace.write(data("mine"), to: "g.txt")
        try await workspace.write(data("B"), to: "f.txt")
        let head = await github.push(["g.txt": "theirs"])
        await #expect(throws: GitHubWorkspaceError.conflict(paths: ["g.txt"])) {
            _ = try await workspace.publish(message: "Mine")
        }

        let conflicts = try await workspace.update()
        #expect(conflicts.map(\.path) == ["g.txt"])
        let conflict = try #require(conflicts.first)
        #expect(text(conflict.base) == "old")
        #expect(text(conflict.local) == "mine")
        #expect(text(conflict.remote) == "theirs")
        #expect(conflict.isRemoteFile)
        #expect(conflict.remoteCommitSHA == head)

        // Updating alone settles nothing, and neither does another edit.
        try await workspace.write(data("mine 2"), to: "g.txt")
        await #expect(throws: GitHubWorkspaceError.conflict(paths: ["g.txt"])) {
            _ = try await workspace.publish(message: "Mine")
        }

        let again = try #require(try await workspace.update().first)
        #expect(text(again.base) == "old")
        #expect(text(again.local) == "mine 2")
        try await workspace.resolve(again, with: data("merged"))
        #expect(try await workspace.update() == [])
        let result = try await workspace.publish(message: "Merged")

        let files = await github.files(at: "main")
        #expect(files["g.txt"]?.text == "merged")
        #expect(files["f.txt"]?.text == "B")
        #expect(await github.commits[result.commitSHA]?.parents == [head])
        #expect(await workspace.changeset.isEmpty)
    }

    struct Case: Sendable, CustomTestStringConvertible {
        var name: String
        var path = "g.txt"
        var mine: String?
        var theirs: String?
        var testDescription: String { name }
    }

    static let cases = [
        Case(name: "both changed", mine: "mine", theirs: "theirs"),
        Case(name: "changed here, deleted there", mine: "mine", theirs: nil),
        Case(name: "deleted here, changed there", mine: nil, theirs: "theirs"),
        Case(name: "both added", path: "docs/new.md", mine: "mine", theirs: "theirs"),
        Case(name: "last file of a directory deleted there", path: "docs/guide.md", mine: "mine", theirs: nil),
    ]

    enum Choice: CaseIterable, Sendable {
        case mine, theirs, merged, neither
    }

    @Test("Every kind of conflict can be settled each way", arguments: cases, Choice.allCases)
    func choices(_ test: Case, _ choice: Choice) async throws {
        let (github, _, workspace) = try await makeWorkspace()

        if let mine = test.mine {
            try await workspace.write(data(mine), to: test.path)
        } else {
            try await workspace.delete(test.path)
        }
        await github.push([test.path: test.theirs])

        let conflict = try #require(try await workspace.update().first)
        #expect(text(conflict.base) == Self.files[test.path])
        #expect(text(conflict.local) == test.mine)
        #expect(text(conflict.remote) == test.theirs)

        let expected: String? = switch choice {
        case .mine: test.mine
        case .theirs: test.theirs
        case .merged: "merged"
        case .neither: nil
        }
        try await workspace.resolve(conflict, with: expected.map(data))
        #expect(text(try await workspace.observe(test.path).content) == expected)

        if expected == test.theirs {
            #expect(await workspace.changeset.isEmpty)
        } else {
            _ = try await workspace.publish(message: "Settled")
        }
        #expect(await github.files(at: "main")[test.path]?.text == expected)
    }

    @Test("Discarding after an update takes the branch's version")
    func discardTakesTheirs() async throws {
        let (github, _, workspace) = try await makeWorkspace()

        try await workspace.write(data("mine"), to: "g.txt")
        await github.push(["g.txt": "theirs"])
        _ = try await workspace.update()
        await workspace.discardChanges(to: "g.txt")

        #expect(text(try await workspace.contents(of: "g.txt")) == "theirs")
        #expect(try await workspace.update() == [])
    }

    static let agreements: [String?] = ["same", nil]

    @Test("Changes the branch already has are dropped", arguments: agreements)
    func agreement(content: String?) async throws {
        let (github, _, workspace) = try await makeWorkspace()

        if let content {
            try await workspace.write(data(content), to: "g.txt")
        } else {
            try await workspace.delete("g.txt")
        }
        await github.push(["g.txt": content])

        #expect(try await workspace.update() == [])
        #expect(await workspace.changeset.isEmpty)
        #expect(text(try await workspace.observe("g.txt").content) == content)
    }

    @Test("Lists a changed file that was deleted on the branch, and its directory")
    func listingAfterRemoteDeletion() async throws {
        let (github, _, workspace) = try await makeWorkspace()

        try await workspace.write(data("mine"), to: "docs/guide.md")
        await github.push(["docs/guide.md": nil])
        _ = try await workspace.update()

        let root = try await workspace.entries()
        #expect(root.first { $0.path == "docs" }?.status == .containsChanges)
        let entry = try #require(try await workspace.entries(in: "docs").first)
        #expect(entry.path == "docs/guide.md")
        #expect(entry.status == .added)
        #expect(entry.size == 4)
    }

    // MARK: - Newer states win

    @Test("A file changed on the branch after resolving is a new conflict")
    func branchMovesAgain() async throws {
        let (github, _, workspace) = try await makeWorkspace()

        try await workspace.write(data("mine"), to: "g.txt")
        await github.push(["g.txt": "theirs"])
        let conflict = try #require(try await workspace.update().first)
        try await workspace.resolve(conflict, with: data("merged"))
        await github.push(["g.txt": "theirs 2"])

        await #expect(throws: GitHubWorkspaceError.conflict(paths: ["g.txt"])) {
            _ = try await workspace.publish(message: "Merged")
        }
        #expect(await github.files(at: "main")["g.txt"]?.text == "theirs 2")
        let next = try #require(try await workspace.update().first)
        #expect(text(next.base) == "theirs")
        #expect(text(next.local) == "merged")
        #expect(text(next.remote) == "theirs 2")
    }

    @Test("A stale resolution keeps the newer edit")
    func staleResolution() async throws {
        let (github, _, workspace) = try await makeWorkspace()

        try await workspace.write(data("mine"), to: "g.txt")
        await github.push(["g.txt": "theirs"])
        let conflict = try #require(try await workspace.update().first)
        try await workspace.write(data("newer"), to: "g.txt")
        await #expect(throws: WorkspaceVersionConflict.self) {
            try await workspace.resolve(conflict, with: data("merged"))
        }
        #expect(text(try await workspace.contents(of: "g.txt")) == "newer")

        // Moving to a newer commit makes earlier conflicts stale too.
        let second = try #require(try await workspace.update().first)
        await github.push(["f.txt": "elsewhere"])
        let third = try #require(try await workspace.update().first)
        await #expect(throws: WorkspaceVersionConflict.self) {
            try await workspace.resolve(second, with: data("merged"))
        }
        try await workspace.resolve(third, with: data("merged"))
        #expect(text(try await workspace.contents(of: "g.txt")) == "merged")
    }

    @Test("Edits made while updating are kept and compared")
    func editDuringUpdate() async throws {
        let (github, transport, workspace) = try await makeWorkspace()

        try await workspace.write(data("mine"), to: "g.txt")
        await github.push(["f.txt": "theirs f", "g.txt": "theirs g"])
        let hold = await transport.hold(.get, containing: "/git/blobs")
        let updating = Task { try await workspace.update() }
        await hold.reached()
        try await workspace.write(data("mine 2"), to: "g.txt")
        try await workspace.write(data("mine f"), to: "f.txt")
        await hold.release()

        let conflicts = try await updating.value
        #expect(conflicts.map(\.path) == ["f.txt", "g.txt"])
        #expect(conflicts.map { text($0.local) } == ["mine f", "mine 2"])
        #expect(conflicts.map { text($0.base) } == ["A", "old"])
        for conflict in conflicts {
            try await workspace.resolve(conflict, with: conflict.local)
        }
        _ = try await workspace.publish(message: "Mine")
        #expect(await github.files(at: "main")["f.txt"]?.text == "mine f")
        #expect(await github.files(at: "main")["g.txt"]?.text == "mine 2")
    }

    @Test("An update waits for a running publish")
    func updateDuringPublish() async throws {
        let (github, transport, workspace) = try await makeWorkspace()

        try await workspace.write(data("B"), to: "f.txt")
        let hold = await transport.hold(.post, containing: "/git/blobs")
        let publishing = Task { try await workspace.publish(message: "Publish") }
        await hold.reached()
        let updating = Task { try await workspace.update() }
        await hold.release()

        let result = try await publishing.value
        #expect(try await updating.value == [])
        #expect(await workspace.changeset.baseCommitSHA == result.commitSHA)
        #expect(await workspace.changeset.isEmpty)
        #expect(await github.files(at: "main")["f.txt"]?.text == "B")
    }

    // MARK: - Failure and special cases

    @Test("A failed or cancelled update changes nothing")
    func failedUpdate() async throws {
        let (github, transport, workspace) = try await makeWorkspace()

        try await workspace.write(data("mine"), to: "g.txt")
        await github.push(["g.txt": "theirs"])
        let before = await workspace.changeset
        let version = try await workspace.version(of: "g.txt")

        await transport.fail(.get, containing: "/git/blobs")
        await #expect(throws: ControlledTransport.Failure.self) { try await workspace.update() }
        #expect(await workspace.changeset == before)

        let hold = await transport.hold(.get, containing: "/git/blobs")
        let updating = Task { try await workspace.update() }
        await hold.reached()
        updating.cancel()
        await hold.release()
        await #expect(throws: CancellationError.self) { try await updating.value }
        #expect(await workspace.changeset == before)
        #expect(try await workspace.version(of: "g.txt") == version)

        // The workspace isn't left waiting.
        #expect(try await workspace.update().count == 1)
    }

    @Test("Unresolved conflicts survive saving and reopening")
    func reopening() async throws {
        let (github, _, workspace) = try await makeWorkspace()

        try await workspace.write(data("mine"), to: "g.txt")
        await github.push(["g.txt": "theirs"])
        let old = try #require(try await workspace.update().first)

        let saved = try await workspace.changeset.encoded()
        let reopened = GitHubWorkspace(client: workspace.client, changeset: try Changeset(encoded: saved))
        await #expect(throws: WorkspaceVersionConflict.self) {
            try await reopened.resolve(old, with: data("merged"))
        }
        let conflict = try #require(try await reopened.update().first)
        #expect(text(conflict.base) == "old")
        try await reopened.resolve(conflict, with: data("merged"))
        _ = try await reopened.publish(message: "Merged")
        #expect(await github.files(at: "main")["g.txt"]?.text == "merged")
    }

    @Test("Keeping a deleted executable keeps its mode")
    func deletedExecutable() async throws {
        let (github, _, workspace) = try await makeWorkspace()

        try await workspace.write(data("#!/bin/bash\n"), to: "run.sh")
        await github.push(["run.sh": nil])
        let conflict = try #require(try await workspace.update().first)
        try await workspace.resolve(conflict, with: conflict.local)
        _ = try await workspace.publish(message: "Keep")

        #expect(await github.files(at: "main")["run.sh"]?.mode == "100755")
    }

    @Test("A directory in place of the file can't take content")
    func directoryOnBranch() async throws {
        let (github, _, workspace) = try await makeWorkspace()

        try await workspace.write(data("mine"), to: "notes")
        await github.push(["notes/index.md": "theirs"])
        let conflict = try #require(try await workspace.update().first)
        #expect(!conflict.isRemoteFile)
        #expect(conflict.remote == nil)
        await #expect(throws: GitHubWorkspaceError.notAFile("notes")) {
            try await workspace.resolve(conflict, with: conflict.local)
        }

        try await workspace.write(try #require(conflict.local), to: "notes.txt")
        await workspace.discardChanges(to: "notes")
        _ = try await workspace.publish(message: "Mine")
        let files = await github.files(at: "main")
        #expect(files["notes.txt"]?.text == "mine")
        #expect(files["notes/index.md"]?.text == "theirs")
    }
}
