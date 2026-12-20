// SPDX-License-Identifier: Apache-2.0
import Foundation
import GitHubAPI
import Testing
@testable import GitHubWorkspace

/// Conditional writes and discards (issue #5).
@Suite("Conditional editing")
struct ConditionalEditingTests {
    static let files = [
        "notes.txt": "cat",
        "build.sh": "#!/bin/sh\n",
        "docs/guide.md": "Guide\n",
    ]

    func makeWorkspace() async throws -> (FakeGitHub, ControlledTransport, GitHubWorkspace) {
        let github = await FakeGitHub(files: Self.files, executables: ["build.sh"])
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

    /// Requests that would publish something.
    func remoteMutations(_ github: FakeGitHub) async -> Int {
        await github.requests.filter { $0.method != .get }.count
    }

    @Test("A stale save or discard conflicts and keeps the newer edit")
    func staleSaveAndDiscard() async throws {
        let (github, _, workspace) = try await makeWorkspace()

        let v0 = try await workspace.observe("notes.txt")
        #expect(text(v0.content) == "cat")
        try await workspace.write(data("dog"), to: "notes.txt", expecting: v0.version)

        for stale in [
            { try await workspace.write(self.data("cat draft"), to: "notes.txt", expecting: v0.version) },
            { try await workspace.discardChanges(to: "notes.txt", expecting: v0.version) },
            { try await workspace.delete("notes.txt", expecting: v0.version) },
        ] as [@Sendable () async throws -> WorkspaceFileVersion] {
            let error = await #expect(throws: WorkspaceVersionConflict.self) { _ = try await stale() }
            #expect(error?.path == "notes.txt")
            #expect(error?.expected == v0.version)
            #expect(error?.current == (try await workspace.version(of: "notes.txt")))
            #expect(text(try await workspace.contents(of: "notes.txt")) == "dog")
            #expect(await workspace.changeset["notes.txt"]?.kind == .write(data("dog")))
        }
        #expect(await remoteMutations(github) == 0)
    }

    @Test("A write held across a suspension loses to a newer edit of the same path")
    func heldWrite() async throws {
        let (_, transport, workspace) = try await makeWorkspace()

        let v0 = try await workspace.version(of: "notes.txt")
        let hold = await transport.hold(.get, containing: "/git/trees/")
        let old = Task { try await workspace.write(data("cat draft"), to: "notes.txt", expecting: v0) }
        await hold.reached()
        try await workspace.write(data("dog"), to: "notes.txt")
        await hold.release()

        await #expect(throws: WorkspaceVersionConflict.self) { _ = try await old.value }
        #expect(text(try await workspace.contents(of: "notes.txt")) == "dog")
    }

    @Test("Cancelling during the read leaves the changeset alone")
    func cancellation() async throws {
        let (_, transport, workspace) = try await makeWorkspace()

        let v0 = try await workspace.version(of: "notes.txt")
        let hold = await transport.hold(.get, containing: "/git/trees/")
        let write = Task { try await workspace.write(data("cat draft"), to: "notes.txt", expecting: v0) }
        await hold.reached()
        write.cancel()
        await hold.release()

        await #expect(throws: CancellationError.self) { _ = try await write.value }
        #expect(await workspace.changeset.isEmpty)
        #expect(try await workspace.version(of: "notes.txt") == v0)

        let discard = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await workspace.discardChanges(to: "notes.txt", expecting: v0)
        }
        await #expect(throws: CancellationError.self) { _ = try await discard.value }
    }

    @Test("Fresh writes, deletions and discards succeed")
    func freshEdits() async throws {
        let (github, _, workspace) = try await makeWorkspace()

        let v0 = try await workspace.observe("notes.txt").version
        let v1 = try await workspace.write(data("dog"), to: "notes.txt", expecting: v0)
        #expect(v1 != v0)
        let v2 = try await workspace.write(data("bird"), to: "notes.txt", expecting: v1)
        let observed = try await workspace.observe("notes.txt")
        #expect(text(observed.content) == "bird")
        #expect(observed.version == v2)

        let v3 = try await workspace.discardChanges(to: "notes.txt", expecting: v2)
        #expect(await workspace.changeset.isEmpty)
        #expect(text(try await workspace.contents(of: "notes.txt")) == "cat")
        // Nothing to discard: nothing changes, not even the version.
        #expect(try await workspace.discardChanges(to: "notes.txt", expecting: v3) == v3)

        let v4 = try await workspace.delete("notes.txt", expecting: v3)
        let deleted = try await workspace.observe("notes.txt")
        #expect(deleted.content == nil)
        #expect(deleted.version == v4)
        #expect(await remoteMutations(github) == 0)
    }

    @Test("Two requests for the same version can't both commit")
    func concurrentRequests() async throws {
        let (_, transport, workspace) = try await makeWorkspace()

        let v0 = try await workspace.version(of: "notes.txt")
        let first = await transport.hold(.get, containing: "/git/trees/")
        let second = await transport.hold(.get, containing: "/git/trees/")
        let a = Task { try await workspace.write(data("a"), to: "notes.txt", expecting: v0) }
        await first.reached()
        let b = Task { try await workspace.write(data("b"), to: "notes.txt", expecting: v0) }
        await second.reached()
        await second.release()
        await first.release()

        var succeeded: [String] = []
        var conflicts = 0
        for (name, task) in [("a", a), ("b", b)] {
            do {
                _ = try await task.value
                succeeded.append(name)
            } catch is WorkspaceVersionConflict {
                conflicts += 1
            }
        }
        #expect(succeeded.count == 1)
        #expect(conflicts == 1)
        #expect(text(try await workspace.contents(of: "notes.txt")) == succeeded.first)
    }

    @Test("Going back to the old content doesn't revive an old version")
    func abaSequence() async throws {
        let (_, _, workspace) = try await makeWorkspace()

        let v0 = try await workspace.observe("notes.txt").version
        try await workspace.write(data("dog"), to: "notes.txt")
        try await workspace.write(data("cat"), to: "notes.txt")
        await #expect(throws: WorkspaceVersionConflict.self) {
            try await workspace.write(data("stale"), to: "notes.txt", expecting: v0)
        }
        await workspace.discardChanges(to: "notes.txt")
        #expect(await workspace.changeset.isEmpty)
        await #expect(throws: WorkspaceVersionConflict.self) {
            try await workspace.write(data("stale"), to: "notes.txt", expecting: v0)
        }
        await #expect(throws: WorkspaceVersionConflict.self) {
            try await workspace.discardChanges(to: "notes.txt", expecting: v0)
        }
    }

    @Test("A missing file has a version; creating it meanwhile makes that version stale")
    func missingFile() async throws {
        let (_, _, workspace) = try await makeWorkspace()

        let missing = try await workspace.observe("new.txt")
        #expect(missing.content == nil)
        await #expect(throws: GitHubWorkspaceError.notFound("new.txt")) {
            try await workspace.delete("new.txt", expecting: missing.version)
        }
        try await workspace.write(data("theirs"), to: "new.txt")
        await #expect(throws: WorkspaceVersionConflict.self) {
            try await workspace.write(data("mine"), to: "new.txt", expecting: missing.version)
        }
        #expect(text(try await workspace.contents(of: "new.txt")) == "theirs")

        let other = try await workspace.observe("other.txt")
        try await workspace.write(data("mine"), to: "other.txt", expecting: other.version)
        #expect(await workspace.changeset["other.txt"]?.isAddition == true)

        await #expect(throws: GitHubWorkspaceError.notAFile("docs")) {
            _ = try await workspace.observe("docs")
        }
    }

    @Test("A version from another workspace or path conflicts")
    func foreignVersion() async throws {
        let (_, _, workspace) = try await makeWorkspace()
        let twin = GitHubWorkspace(client: workspace.client, changeset: await workspace.changeset)

        let notes = try await workspace.version(of: "notes.txt")
        await #expect(throws: WorkspaceVersionConflict.self) {
            try await twin.write(data("x"), to: "notes.txt", expecting: notes)
        }
        await #expect(throws: WorkspaceVersionConflict.self) {
            try await workspace.write(data("x"), to: "docs/guide.md", expecting: notes)
        }
        // Equivalent spellings of the path are the same file.
        try await workspace.write(data("x"), to: "/notes.txt", expecting: notes)
        #expect(await twin.changeset.isEmpty)
    }

    @Test("Moves, discarding everything and publishing make versions stale")
    func invalidation() async throws {
        let (github, _, workspace) = try await makeWorkspace()

        let notes = try await workspace.version(of: "notes.txt")
        let moved = try await workspace.version(of: "moved.txt")
        try await workspace.move("notes.txt", to: "moved.txt")
        for (path, version) in [("notes.txt", notes), ("moved.txt", moved)] {
            await #expect(throws: WorkspaceVersionConflict.self) {
                try await workspace.write(data("x"), to: path, expecting: version)
            }
        }

        let beforeDiscard = try await workspace.version(of: "moved.txt")
        await workspace.discardAllChanges()
        await #expect(throws: WorkspaceVersionConflict.self) {
            try await workspace.write(data("x"), to: "moved.txt", expecting: beforeDiscard)
        }

        // Publishing makes the published paths stale. Files no one changed
        // keep their versions while the branch didn't move elsewhere.
        let guide = try await workspace.write(data("Mine\n"), to: "docs/guide.md", expecting: workspace.version(of: "docs/guide.md"))
        var untouched = try await workspace.version(of: "build.sh")
        _ = try await workspace.publish(message: "Mine")
        #expect(await github.files(at: "main")["docs/guide.md"]?.text == "Mine\n")
        await #expect(throws: WorkspaceVersionConflict.self) {
            try await workspace.discardChanges(to: "docs/guide.md", expecting: guide)
        }
        untouched = try await workspace.write(data("#!/bin/sh\n# 1\n"), to: "build.sh", expecting: untouched)
        await workspace.discardAllChanges()

        // After building on others' commits, every version is stale.
        let stale = try await workspace.version(of: "build.sh")
        try await workspace.write(data("Again\n"), to: "docs/guide.md")
        await github.push(["README.md": "Theirs\n"])
        _ = try await workspace.publish(message: "Again")
        await #expect(throws: WorkspaceVersionConflict.self) {
            try await workspace.write(data("x"), to: "build.sh", expecting: stale)
        }
    }

    @Test("Restoring a changeset keeps bases and modes and starts new versions")
    func restoration() async throws {
        let (github, _, workspace) = try await makeWorkspace()

        let script = try await workspace.observe("build.sh")
        try await workspace.write(data("#!/bin/sh\necho hi\n"), to: "build.sh", expecting: script.version)
        let saved = try await workspace.changeset.encoded()
        let original = try #require(await workspace.changeset["build.sh"])
        #expect(original.baseMode == "100755")
        #expect(original.baseBlobSHA != nil)
        #expect(await remoteMutations(github) == 0)

        let restored = GitHubWorkspace(client: workspace.client, changeset: try Changeset(encoded: saved))
        #expect(await restored.changeset["build.sh"] == original)
        await #expect(throws: WorkspaceVersionConflict.self) {
            try await restored.write(data("stale"), to: "build.sh", expecting: script.version)
        }
        let fresh = try await restored.observe("build.sh")
        #expect(text(fresh.content) == "#!/bin/sh\necho hi\n")
        try await restored.write(data("#!/bin/sh\necho bye\n"), to: "build.sh", expecting: fresh.version)
        #expect(await restored.changeset["build.sh"]?.baseBlobSHA == original.baseBlobSHA)

        _ = try await restored.publish(message: "Restored")
        let file = await github.files(at: "main")["build.sh"]
        #expect(file?.text == "#!/bin/sh\necho bye\n")
        #expect(file?.mode == "100755")
    }
}
