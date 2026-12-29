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
}
