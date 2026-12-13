// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import GitHubAPI

@Suite("Repositories and contents")
struct ContentsTests {
    @Test("Decodes a repository")
    func repository() async throws {
        let transport = MockTransport([.json(Fixtures.repository())])
        let client = GitHubClient(token: nil, transport: transport)

        let repository = try await client.repository(owner: "octocat", name: "Hello-World")

        #expect(repository.id == 1_296_269)
        #expect(repository.fullName == "octocat/Hello-World")
        #expect(repository.owner.login == "octocat")
        #expect(repository.isPrivate == false)
        #expect(repository.defaultBranch == "main")
        #expect(repository.pushedAt == Date(timeIntervalSince1970: 1_797_180_814))
        #expect(repository.permissions == GitHubRepository.Permissions(admin: true, push: true, pull: true))
    }

    @Test("Decodes branches")
    func branches() async throws {
        let transport = MockTransport([.json(#"""
        [{"name":"main","commit":{"sha":"c5b97d5ae6c19d5c5df71a34c7fbeeda2479ccbc","url":"https://api.github.com/x"},"protected":true},
         {"name":"feature/a b","commit":{"sha":"0123"},"protected":false}]
        """#)])
        let client = GitHubClient(token: nil, transport: transport)

        let page = try await client.branches(owner: "octocat", repository: "Hello-World")

        #expect(page.items == [
            GitHubBranch(name: "main", commitSHA: "c5b97d5ae6c19d5c5df71a34c7fbeeda2479ccbc", isProtected: true),
            GitHubBranch(name: "feature/a b", commitSHA: "0123"),
        ])
        #expect(!page.hasNextPage)
    }

    @Test("Reads a file with Base64 content broken into lines")
    func file() async throws {
        let transport = MockTransport([.json(#"""
        {"type":"file","encoding":"base64","size":12,"name":"My File.md","path":"docs/My File.md",
         "content":"SGVsbG8s\nIHdvcmxk\nIQ==\n","sha":"3d21ec53a331a6f037a91c368710b99387d012c1"}
        """#)])
        let client = GitHubClient(token: nil, transport: transport)

        let contents = try await client.contents(owner: "octocat", repository: "Hello-World", path: "docs/My File.md", ref: "main")

        guard case .file(let file) = contents else {
            Issue.record("Expected a file, got \(contents)")
            return
        }
        #expect(file.name == "My File.md")
        #expect(file.sha == "3d21ec53a331a6f037a91c368710b99387d012c1")
        #expect(file.content == Data("Hello, world!".utf8))
        let request = try #require(await transport.requests.first)
        #expect(request.url.absoluteString
            == "https://api.github.com/repos/octocat/Hello-World/contents/docs/My%20File.md?ref=main")
    }

    @Test("Reads a directory listing")
    func directory() async throws {
        let transport = MockTransport([.json(#"""
        [{"type":"dir","name":"Sources","path":"Sources","sha":"aaa","size":0},
         {"type":"file","name":"README.md","path":"README.md","sha":"bbb","size":42},
         {"type":"symlink","name":"link","path":"link","sha":"ccc","size":7},
         {"type":"future","name":"odd","path":"odd","sha":"ddd","size":0}]
        """#)])
        let client = GitHubClient(token: nil, transport: transport)

        let contents = try await client.contents(owner: "octocat", repository: "Hello-World")

        #expect(contents == .directory([
            GitHubContentEntry(kind: .directory, name: "Sources", path: "Sources", sha: "aaa"),
            GitHubContentEntry(kind: .file, name: "README.md", path: "README.md", sha: "bbb", size: 42),
            GitHubContentEntry(kind: .symlink, name: "link", path: "link", sha: "ccc", size: 7),
            GitHubContentEntry(kind: nil, name: "odd", path: "odd", sha: "ddd"),
        ]))
        let request = try #require(await transport.requests.first)
        #expect(request.url.absoluteString == "https://api.github.com/repos/octocat/Hello-World/contents")
    }

    @Test("Reads an empty file as empty content")
    func emptyFile() async throws {
        let transport = MockTransport([.json(#"""
        {"type":"file","encoding":"base64","size":0,"name":"empty","path":"empty","content":"","sha":"e69de29"}
        """#)])
        let client = GitHubClient(token: nil, transport: transport)

        let file = try await client.fileData(owner: "o", repository: "r", path: "empty")

        #expect(file.content == Data())
        #expect(await transport.requests.count == 1)
    }

    @Test("Reads a file over 1 MB through its blob")
    func largeFile() async throws {
        let transport = MockTransport([
            .json(#"""
            {"type":"file","encoding":"none","size":2000000,"name":"big.txt","path":"big.txt","content":"","sha":"abc123"}
            """#),
            .json(#"{"sha":"abc123","size":5,"encoding":"base64","content":"aGVsbG8=\n","node_id":"x"}"#),
        ])
        let client = GitHubClient(token: nil, transport: transport)

        let file = try await client.fileData(owner: "o", repository: "r", path: "big.txt")

        #expect(file.content == Data("hello".utf8))
        let requests = await transport.requests
        #expect(requests.map(\.url.absoluteString) == [
            "https://api.github.com/repos/o/r/contents/big.txt",
            "https://api.github.com/repos/o/r/git/blobs/abc123",
        ])
    }

    @Test("Refuses a directory as file data")
    func directoryAsFile() async throws {
        let transport = MockTransport([.json("[]")])
        let client = GitHubClient(token: nil, transport: transport)

        await #expect(throws: GitHubError.invalidResponse("docs is a directory")) {
            _ = try await client.fileData(owner: "o", repository: "r", path: "docs")
        }
    }

    @Test("Reads a recursive tree")
    func tree() async throws {
        let transport = MockTransport([.json(#"""
        {"sha":"tree1","url":"https://api.github.com/x","truncated":false,"tree":[
          {"path":"README.md","mode":"100644","type":"blob","sha":"b1","size":30},
          {"path":"Sources","mode":"040000","type":"tree","sha":"t2"},
          {"path":"Vendor/lib","mode":"160000","type":"commit","sha":"c3"}]}
        """#)])
        let client = GitHubClient(token: nil, transport: transport)

        let tree = try await client.tree(owner: "o", repository: "r", sha: "main", recursive: true)

        #expect(tree == GitHubTree(sha: "tree1", entries: [
            .init(path: "README.md", mode: "100644", kind: .blob, sha: "b1", size: 30),
            .init(path: "Sources", mode: "040000", kind: .tree, sha: "t2"),
            .init(path: "Vendor/lib", mode: "160000", kind: .commit, sha: "c3"),
        ]))
        let request = try #require(await transport.requests.first)
        #expect(request.url.absoluteString == "https://api.github.com/repos/o/r/git/trees/main?recursive=1")
    }

    @Test("Rejects malformed JSON as an invalid response")
    func malformed() async throws {
        let transport = MockTransport([.json("{not json")])
        let client = GitHubClient(token: nil, transport: transport)

        await #expect(throws: GitHubError.self) {
            _ = try await client.authenticatedUser()
        }
    }
}
