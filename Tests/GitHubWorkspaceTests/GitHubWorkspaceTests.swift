// SPDX-License-Identifier: Apache-2.0
import Foundation
import GitHubAPI
import Testing
@testable import GitHubWorkspace

@Suite("GitHubWorkspace")
struct GitHubWorkspaceTests {
    static let files = [
        "README.md": "# Notes\n",
        "build.sh": "#!/bin/sh\necho hi\n",
        "docs/guide.md": "Guide\n",
        "docs/api/index.md": "API\n",
    ]

    func makeWorkspace() async throws -> (FakeGitHub, GitHubWorkspace) {
        let github = await FakeGitHub(files: Self.files, executables: ["build.sh"])
        let client = GitHubClient(token: GitHubToken("secret"), transport: github)
        let workspace = try await GitHubWorkspace.open(client: client, owner: "octo", repository: "notes")
        return (github, workspace)
    }

    func text(_ data: Data) -> String {
        String(decoding: data, as: UTF8.self)
    }

    // MARK: - Opening and reading

    @Test("Opens the default branch at its current commit")
    func open() async throws {
        let (github, workspace) = try await makeWorkspace()

        let changeset = await workspace.changeset
        #expect(changeset.location == RepositoryLocation(owner: "octo", repository: "notes", branch: "main"))
        #expect(changeset.baseCommitSHA == (await github.refs["main"]))
        #expect(changeset.isEmpty)
    }

    @Test("Lists directories first, then files by name")
    func listing() async throws {
        let (_, workspace) = try await makeWorkspace()

        let root = try await workspace.entries()
        #expect(root.map(\.name) == ["docs", "build.sh", "README.md"])
        #expect(root.map(\.kind) == [.directory, .file, .file])
        #expect(root.allSatisfy { $0.status == .unchanged })

        let docs = try await workspace.entries(in: "docs/")
        #expect(docs.map(\.path) == ["docs/api", "docs/guide.md"])
        #expect(docs[1].size == 6)
    }

    @Test("Shows unpublished changes in listings")
    func listingWithChanges() async throws {
        let (_, workspace) = try await makeWorkspace()

        try await workspace.write(Data("Changed\n".utf8), to: "docs/guide.md")
        try await workspace.delete("README.md")
        try await workspace.write(Data("New\n".utf8), to: "drafts/2026/idea.md")
        try await workspace.write(Data("Top\n".utf8), to: "todo.txt")

        let root = try await workspace.entries()
        let status = Dictionary(uniqueKeysWithValues: root.map { ($0.name, $0.status) })
        #expect(status == [
            "docs": .containsChanges, "drafts": .containsChanges, "build.sh": .unchanged,
            "README.md": .deleted, "todo.txt": .added,
        ])
        let drafts = try await workspace.entries(in: "drafts")
        #expect(drafts.map(\.path) == ["drafts/2026"])
        let year = try await workspace.entries(in: "drafts/2026")
        #expect(year == [WorkspaceEntry(name: "idea.md", path: "drafts/2026/idea.md", kind: .file, status: .added, size: 4)])
        let docs = try await workspace.entries(in: "docs")
        #expect(docs.first { $0.name == "guide.md" }?.status == .modified)
        await #expect(throws: GitHubWorkspaceError.notFound("missing")) {
            _ = try await workspace.entries(in: "missing")
        }
    }

    @Test("Reads files, preferring unpublished content")
    func reading() async throws {
        let (_, workspace) = try await makeWorkspace()

        #expect(text(try await workspace.contents(of: "docs/api/index.md")) == "API\n")
        try await workspace.write(Data("Draft\n".utf8), to: "docs/api/index.md")
        #expect(text(try await workspace.contents(of: "/docs/api/index.md")) == "Draft\n")
        try await workspace.delete("README.md")

        await #expect(throws: GitHubWorkspaceError.notFound("README.md")) {
            _ = try await workspace.contents(of: "README.md")
        }
        await #expect(throws: GitHubWorkspaceError.notAFile("docs")) {
            _ = try await workspace.contents(of: "docs")
        }
        await #expect(throws: GitHubWorkspaceError.invalidPath("docs/../secret")) {
            _ = try await workspace.contents(of: "docs/../secret")
        }
    }

    @Test("Loads each tree once")
    func treeCache() async throws {
        let (github, workspace) = try await makeWorkspace()

        _ = try await workspace.entries(in: "docs")
        _ = try await workspace.entries(in: "docs")
        _ = try await workspace.contents(of: "docs/guide.md")

        #expect(await github.count(.get, containing: "/git/trees/") == 2)
    }

    // MARK: - Editing

    @Test("Deleting a new file drops it; deleting a missing file fails")
    func deleting() async throws {
        let (_, workspace) = try await makeWorkspace()

        try await workspace.write(Data("x".utf8), to: "new.txt")
        try await workspace.delete("new.txt")
        #expect(await workspace.changeset.isEmpty)

        await #expect(throws: GitHubWorkspaceError.notFound("nothing.txt")) {
            try await workspace.delete("nothing.txt")
        }
        await #expect(throws: GitHubWorkspaceError.notAFile("docs")) {
            try await workspace.delete("docs")
        }
    }

    @Test("Moves a file and keeps it executable")
    func moving() async throws {
        let (github, workspace) = try await makeWorkspace()

        try await workspace.move("build.sh", to: "scripts/build.sh")
        await #expect(throws: GitHubWorkspaceError.alreadyExists("docs/guide.md")) {
            try await workspace.move("README.md", to: "docs/guide.md")
        }
        _ = try await workspace.publish(message: "Move the build script")

        let files = await github.files(at: "main")
        #expect(files["build.sh"] == nil)
        #expect(files["scripts/build.sh"]?.text == "#!/bin/sh\necho hi\n")
        #expect(files["scripts/build.sh"]?.mode == "100755")
    }

    @Test("Discards changes")
    func discarding() async throws {
        let (_, workspace) = try await makeWorkspace()

        try await workspace.write(Data("a".utf8), to: "a.txt")
        try await workspace.write(Data("b".utf8), to: "b.txt")
        await workspace.discardChanges(to: "a.txt")
        #expect(await workspace.changeset.paths == ["b.txt"])
        await workspace.discardAllChanges()
        #expect(await workspace.changeset.isEmpty)
    }

    // MARK: - Publishing

    @Test("Publishes all changes as one commit on the branch")
    func publish() async throws {
        let (github, workspace) = try await makeWorkspace()
        let base = await github.refs["main"]!

        try await workspace.write(Data("# Notes\n\nMore.\n".utf8), to: "README.md")
        try await workspace.write(Data("#!/bin/sh\necho bye\n".utf8), to: "build.sh")
        try await workspace.write(Data("New\n".utf8), to: "docs/new.md")
        try await workspace.delete("docs/api/index.md")
        let result = try await workspace.publish(message: "Update the notes")

        #expect(result.branch == "main")
        #expect(result.pullRequest == nil)
        #expect(await github.refs["main"] == result.commitSHA)
        let commit = try #require(await github.commits[result.commitSHA])
        #expect(commit.parents == [base])
        #expect(commit.message == "Update the notes")
        let files = await github.files(at: "main")
        #expect(files.mapValues { $0.text } == [
            "README.md": "# Notes\n\nMore.\n",
            "build.sh": "#!/bin/sh\necho bye\n",
            "docs/guide.md": "Guide\n",
            "docs/new.md": "New\n",
        ])
        #expect(files["build.sh"]?.mode == "100755")
        #expect(files["docs/new.md"]?.mode == "100644")

        let changeset = await workspace.changeset
        #expect(changeset.isEmpty)
        #expect(changeset.baseCommitSHA == result.commitSHA)
        #expect(text(try await workspace.contents(of: "README.md")) == "# Notes\n\nMore.\n")
        await #expect(throws: GitHubWorkspaceError.nothingToPublish) {
            _ = try await workspace.publish(message: "Again")
        }
    }

    @Test("Builds on a branch that moved, when the changes don't overlap")
    func publishAfterUnrelatedPush() async throws {
        let (github, workspace) = try await makeWorkspace()

        try await workspace.write(Data("Mine\n".utf8), to: "docs/guide.md")
        let theirs = await github.push(["README.md": "# Theirs\n", "docs/other.md": "Other\n"])
        let result = try await workspace.publish(message: "Mine")

        let commit = try #require(await github.commits[result.commitSHA])
        #expect(commit.parents == [theirs])
        let files = await github.files(at: "main").mapValues { $0.text }
        #expect(files["README.md"] == "# Theirs\n")
        #expect(files["docs/other.md"] == "Other\n")
        #expect(files["docs/guide.md"] == "Mine\n")
    }

    static let otherChanges: [[String: String?]] = [
        ["docs/guide.md": "Theirs\n"],
        ["docs/guide.md": nil],
    ]

    @Test("Refuses to publish over someone else's change to the same file", arguments: otherChanges)
    func conflict(theirs: [String: String?]) async throws {
        let (github, workspace) = try await makeWorkspace()

        try await workspace.write(Data("Mine\n".utf8), to: "docs/guide.md")
        try await workspace.write(Data("Fine\n".utf8), to: "README.md")
        let head = await github.push(theirs)

        await #expect(throws: GitHubWorkspaceError.conflict(paths: ["docs/guide.md"])) {
            _ = try await workspace.publish(message: "Mine")
        }
        #expect(await github.refs["main"] == head)
        #expect(await workspace.changeset.paths == ["README.md", "docs/guide.md"])
    }

    @Test("Refuses to publish a new file that someone else created meanwhile")
    func conflictingAddition() async throws {
        let (github, workspace) = try await makeWorkspace()

        try await workspace.write(Data("Mine\n".utf8), to: "docs/new.md")
        await github.push(["docs/new.md": "Theirs\n"])

        await #expect(throws: GitHubWorkspaceError.conflict(paths: ["docs/new.md"])) {
            _ = try await workspace.publish(message: "Mine")
        }
    }

    @Test("Tries again when the branch moves during publishing")
    func race() async throws {
        let (github, workspace) = try await makeWorkspace()

        try await workspace.write(Data("Mine\n".utf8), to: "docs/guide.md")
        await github.interjectBeforeNextUpdate(["README.md": "# Theirs\n"])
        let result = try await workspace.publish(message: "Mine")

        let files = await github.files(at: "main").mapValues { $0.text }
        #expect(files["README.md"] == "# Theirs\n")
        #expect(files["docs/guide.md"] == "Mine\n")
        #expect(await github.refs["main"] == result.commitSHA)
        #expect(await github.count(.patch, containing: "/git/refs/heads/main") == 2)
        #expect(await github.count(.post, containing: "/git/blobs") == 1)
    }

    @Test("Publishes to a new branch with a pull request")
    func publishToNewBranch() async throws {
        let (github, workspace) = try await makeWorkspace()
        let main = await github.refs["main"]

        try await workspace.write(Data("Proposal\n".utf8), to: "docs/guide.md")
        let result = try await workspace.publish(
            message: "Propose a new guide\n\nDetails.",
            to: .newBranch("guide/proposal", pullRequest: PullRequestOptions(body: "Please review", isDraft: true))
        )

        #expect(result.branch == "guide/proposal")
        #expect(await github.refs["main"] == main)
        #expect(await github.refs["guide/proposal"] == result.commitSHA)
        let pullRequest = try #require(result.pullRequest)
        #expect(pullRequest.number == 1)
        #expect(pullRequest.isDraft)
        let opened = try #require(await github.pullRequests.first)
        #expect(opened.title == "Propose a new guide")
        #expect(opened.head == "guide/proposal")
        #expect(opened.base == "main")
        #expect(opened.body == "Please review")
        #expect(await workspace.location.branch == "guide/proposal")
        #expect(await workspace.changeset.isEmpty)
    }

    // MARK: - Saving

    @Test("Saves and restores unpublished changes")
    func persistence() async throws {
        let (github, workspace) = try await makeWorkspace()

        try await workspace.write(Data([0, 1, 2, 255]), to: "data.bin")
        try await workspace.delete("README.md")
        let saved = try await workspace.changeset.encoded()

        let restored = try Changeset(encoded: saved)
        #expect(restored == (await workspace.changeset))

        let reopened = GitHubWorkspace(client: workspace.client, changeset: restored)
        #expect(try await reopened.contents(of: "data.bin") == Data([0, 1, 2, 255]))
        _ = try await reopened.publish(message: "Restored")
        let files = await github.files(at: "main")
        #expect(files["README.md"] == nil)
        #expect(files["data.bin"] != nil)
    }
}
