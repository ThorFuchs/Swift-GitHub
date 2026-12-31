// SPDX-License-Identifier: Apache-2.0
import Foundation
import GitHubAPI
import Testing

/// A document and the index of its references, which are only valid together.
private struct Pair: Equatable {
    var page: Data
    var links: Data
}

/// Plays a branch with immutable commits. Everything stays in this process.
private actor RevisionServer: HTTPTransport {
    typealias Files = [String: Data]

    struct Commit {
        var parents: [String]
        var message: String
        var files: Files
    }

    /// What happens to a commit request.
    enum Delivery {
        case answered
        /// The commit is created, but its answer is lost.
        case answerLost
        /// The connection drops before GitHub handles the request.
        case requestLost
    }

    private(set) var head: String
    private(set) var commits: [String: Commit]
    private(set) var requests: [HTTPRequest] = []
    private var delivery = Delivery.answered
    private var othersBeforeCommit: [Files] = []
    private var othersAfterRead: [Files] = []
    private var undelivered: HTTPRequest?
    private var blobs: [Data] = []

    init(files: Files) {
        head = Self.sha(1)
        commits = [head: Commit(parents: [], message: "Start", files: files)]
    }

    var posts: [HTTPRequest] { requests.filter { $0.method != .get } }

    func forgetRequests() { requests = [] }
    func setDelivery(_ delivery: Delivery) { self.delivery = delivery }
    /// Someone else's commits that land just before the next commit request.
    func beforeCommit(_ changes: [Files]) { othersBeforeCommit = changes }
    /// Someone else's commits, one after each of the next reads.
    func afterReads(_ changes: [Files]) { othersAfterRead = changes }

    /// Commits as someone else does.
    @discardableResult
    func push(_ changes: Files, message: String = "Theirs", parents: [String]? = nil) -> String {
        let parents = parents ?? [head]
        let base = parents.first.flatMap { commits[$0]?.files } ?? [:]
        let sha = Self.sha(commits.count + 1)
        commits[sha] = Commit(parents: parents, message: message, files: base.merging(changes) { $1 })
        head = sha
        return sha
    }

    /// Replaces the branch's history.
    func rewrite(_ files: Files) { push(files, parents: []) }

    /// Handles a commit request that was under way all the time.
    func deliverLate() throws {
        _ = try commit(#require(undelivered))
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        requests.append(request)
        if request.method == .post, request.url.path == "/graphql" {
            for changes in othersBeforeCommit { push(changes) }
            othersBeforeCommit = []
            switch delivery {
            case .answered:
                return try commit(request)
            case .answerLost:
                _ = try commit(request)
            case .requestLost:
                undelivered = request
            }
            throw URLError(.networkConnectionLost)
        }
        try #require(request.method == .get)
        let response = try read(request.url)
        if !othersAfterRead.isEmpty { push(othersAfterRead.removeFirst()) }
        return response
    }

    /// GitHub's comparison with the expected head and the commit, in one step.
    private func commit(_ request: HTTPRequest) throws -> HTTPResponse {
        let body = try JSONSerialization.jsonObject(with: #require(request.body)) as? [String: Any]
        let input = try #require((body?["variables"] as? [String: Any])?["input"] as? [String: Any])
        let expected = try #require(input["expectedHeadOid"] as? String)
        guard expected == head else { return .json(ConditionalCommitTests.staleAnswer(expected)) }
        let additions = try #require((input["fileChanges"] as? [String: Any])?["additions"] as? [[String: String]])
        var files: Files = [:]
        for addition in additions {
            let path = try #require(addition["path"])
            let contents = try #require(addition["contents"])
            files[path] = Data(base64Encoded: contents)
        }
        let message = try #require((input["message"] as? [String: String])?["headline"])
        return .json(ConditionalCommitTests.answer(sha: push(files, message: message)))
    }

    private func read(_ url: URL) throws -> HTTPResponse {
        let root = "/repos/octocat/Hello-World/"
        try #require(url.path.hasPrefix(root))
        let path = String(url.path.dropFirst(root.count))
        if path == "git/ref/heads/main" {
            return try json(["ref": "refs/heads/main", "object": ["type": "commit", "sha": head]])
        }
        if path.hasPrefix("git/commits/"), let commit = commits[url.lastPathComponent] {
            return try json([
                "sha": url.lastPathComponent, "tree": ["sha": Self.sha(0)],
                "parents": commit.parents.map { ["sha": $0] }, "message": commit.message,
            ])
        }
        if path.hasPrefix("contents/") {
            // Without a ref, or with the branch's name, it's whatever the branch has now.
            let ref = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "ref" }?.value
            let sha = ref == nil || ref == "main" ? head : ref!
            let file = String(path.dropFirst("contents/".count))
            if let content = commits[sha]?.files[file] {
                return try json([
                    "type": "file", "name": url.lastPathComponent, "path": file, "sha": blobSHA(content), "size": content.count,
                    "encoding": "base64",
                    "content": content.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed]),
                ])
            }
        }
        return .json(#"{"message":"Not Found"}"#, status: 404)
    }

    /// Equal content has an equal SHA, as in Git.
    private func blobSHA(_ content: Data) -> String {
        if !blobs.contains(content) { blobs.append(content) }
        return Self.sha(0xb10b_0000 + blobs.firstIndex(of: content)!)
    }

    private func json(_ value: [String: Any]) throws -> HTTPResponse {
        HTTPResponse(statusCode: 200, headers: [:], body: try JSONSerialization.data(withJSONObject: value))
    }

    private static func sha(_ number: Int) -> String {
        let digits = String(number, radix: 16)
        return String(repeating: "0", count: 40 - digits.count) + digits
    }
}

/// An application that saves a page with its index, written with the public
/// API only. How it reads the files and what it does after an unknown outcome
/// is its own policy, not the package's.
private struct Consumer {
    static let page = "docs/page.json"
    static let links = "docs/links.json"

    /// What reading back can show. None of the cases says who committed.
    enum Inspection: Equatable {
        /// The branch still points to the reviewed commit. The request may
        /// still be under way.
        case unmoved
        /// The commit on top of the reviewed one has both files as intended.
        case pair(GitHubCommit)
        /// The commit on top of the reviewed one has another page or index.
        case otherContent(GitHubCommit)
        /// No commit directly on top of the reviewed one was found.
        case unresolved
    }

    var client: GitHubClient

    func head() async throws -> String {
        try await client.branchReference(owner: "octocat", repository: "Hello-World", branch: "main").objectSHA
    }

    func file(_ path: String, at ref: String) async throws -> GitHubFile {
        try await client.fileData(owner: "octocat", repository: "Hello-World", path: path, ref: ref)
    }

    func pair(at ref: String) async throws -> Pair {
        let page = try await file(Self.page, at: ref)
        let links = try await file(Self.links, at: ref)
        return Pair(page: try #require(page.content), links: try #require(links.content))
    }

    func save(_ pair: Pair, reviewed: String) async throws -> GitHubBranchCommit {
        try await client.commitFiles(
            owner: "octocat", repository: "Hello-World", branch: "main",
            expectedHeadSHA: reviewed, message: "Mine",
            changes: [.write(path: Self.page, content: pair.page), .write(path: Self.links, content: pair.links)]
        )
    }

    /// Looks once for a commit of the pair on top of the reviewed commit. It
    /// reads the branch once and everything else by commit. It never writes.
    func inspect(_ intended: Pair, reviewed: String, maximumCommits: Int = 5) async throws -> Inspection {
        var sha = try await head()
        if sha == reviewed { return .unmoved }
        for _ in 0..<maximumCommits {
            let candidate = try await client.commit(owner: "octocat", repository: "Hello-World", sha: sha)
            if candidate.parentSHAs == [reviewed] {
                return try await pair(at: candidate.sha) == intended ? .pair(candidate) : .otherContent(candidate)
            }
            guard let parent = candidate.parentSHAs.first, parent != reviewed else { break }
            sha = parent
        }
        return .unresolved
    }
}

@Suite("Two files at one revision", .timeLimit(.minutes(1)))
struct TwoFileRevisionTests {
    /// Nested, with composed, decomposed and escaped characters, uneven
    /// spacing and no newline at the end. Decoding and encoding would change it.
    private static let pageText = """
    {"title":"Grüße aus Zürich", "body" : {"blocks":[
      {"kind":"text","text":"Cafe\u{301} \\u00e9 日本語 👩‍💻"},
    \t{"kind":"list","items":[{"ref":"a","label":"Übersicht"},{"ref":"b", "label":null}]}
    ]},"z":1.0,"a":1e2}
    """
    private static let notes = Data([0xef, 0xbb, 0xbf, 0x7b, 0x7d, 0x0d, 0x0a, 0x00, 0xff])

    private let old = Pair(page: Data(pageText.utf8), links: Data(#"{"a":["Übersicht"],"b":[]}"#.utf8))
    private let new = Pair(
        page: Data(pageText.replacingOccurrences(of: #""label":null"#, with: #""label":"Straße""#).utf8),
        links: Data(#"{"a":["Übersicht"],"b":["Straße"]}"#.utf8)
    )
    private let theirPage = Data(#"{"title":"Theirs"}"#.utf8)
    private let theirLinks = Data(#"{"a":[],"b":[]}"#.utf8)

    private func setUp() async throws -> (server: RevisionServer, app: Consumer, reviewed: String) {
        let server = RevisionServer(files: [
            Consumer.page: old.page, Consumer.links: old.links, "docs/notes.json": Self.notes,
        ])
        let app = Consumer(client: GitHubClient(token: GitHubToken("synthetic"), transport: server))
        return (server, app, await server.head)
    }

    /// The method and what follows the repository or host in each request.
    private func log(_ server: RevisionServer) async -> [String] {
        await server.requests.map { request in
            let url = request.url.absoluteString
                .replacingOccurrences(of: "https://api.github.com/repos/octocat/Hello-World/", with: "")
                .replacingOccurrences(of: "https://api.github.com/", with: "")
            return request.method.rawValue + " " + url
        }
    }

    @Test("Reads both files of one commit while the branch moves between the reads")
    func pinnedReads() async throws {
        let (server, app, reviewed) = try await setUp()
        // One commit lands after the branch is read, another between the files.
        await server.afterReads([[Consumer.page: theirPage], [Consumer.links: theirLinks]])

        let sha = try await app.head()
        let pair = try await app.pair(at: sha)

        #expect(sha == reviewed)
        #expect(pair == old)
        #expect(await server.head != reviewed)
        #expect(await log(server) == [
            "GET git/ref/heads/main",
            "GET contents/docs/page.json?ref=\(reviewed)",
            "GET contents/docs/links.json?ref=\(reviewed)",
        ])
    }

    @Test("Reading by branch name instead can mix two commits")
    func unpinnedReads() async throws {
        let (server, app, _) = try await setUp()
        await server.afterReads([[Consumer.page: new.page, Consumer.links: new.links]])

        #expect(try await app.pair(at: "main") == Pair(page: old.page, links: new.links))
    }

    @Test("Commits both files in one request and reads them back at the confirmed commit")
    func confirmed() async throws {
        let (server, app, reviewed) = try await setUp()

        let commit = try await app.save(new, reviewed: reviewed)
        await server.push([Consumer.links: theirLinks])

        #expect(try await app.pair(at: commit.sha) == new)
        #expect(try await app.pair(at: reviewed) == old)
        let before = try await app.file("docs/notes.json", at: reviewed)
        let after = try await app.file("docs/notes.json", at: commit.sha)
        #expect(after == before)
        #expect(after.content == Self.notes)

        let posts = await server.posts
        #expect(posts.count == 1)
        #expect(await server.requests.count == 7)
        let input = (posts.first?.bodyObject?["variables"] as? NSDictionary)?["input"] as? NSDictionary
        #expect(input?["expectedHeadOid"] as? String == reviewed)
        #expect(input?["fileChanges"] as? NSDictionary == [
            "additions": [
                ["path": Consumer.page, "contents": new.page.base64EncodedString()],
                ["path": Consumer.links, "contents": new.links.base64EncodedString()],
            ],
            "deletions": [] as [String],
        ] as NSDictionary)
    }

    @Test("A change to the index alone, during the save, commits neither file")
    func indexChanged() async throws {
        let (server, app, reviewed) = try await setUp()
        await server.beforeCommit([[Consumer.links: theirLinks]])

        let error = await #expect(throws: GitHubCommitError.self) { _ = try await app.save(new, reviewed: reviewed) }

        guard case .staleHead(reviewed, _) = error else { Issue.record("\(String(describing: error))"); return }
        #expect(await log(server) == ["POST graphql"])
        #expect(await server.commits.count == 2)
        // The page still fits the old index only, so the new head needs a review.
        #expect(try await app.pair(at: app.head()) == Pair(page: old.page, links: theirLinks))
        #expect(await server.posts.count == 1)
    }

    /// Saves with a lost answer and forgets the requests up to here.
    private func saveLosingAnswer(_ server: RevisionServer, _ app: Consumer, reviewed: String, _ delivery: RevisionServer.Delivery) async throws {
        await server.setDelivery(delivery)
        let error = await #expect(throws: GitHubCommitError.self) { _ = try await app.save(new, reviewed: reviewed) }
        #expect(error?.needsReadback == true)
        #expect(await log(server) == ["POST graphql"])
        await server.forgetRequests()
    }

    /// The requests of an inspection that reads these commits and then both files of the last.
    private func inspection(_ commits: [String]) -> [String] {
        ["GET git/ref/heads/main"] + commits.map { "GET git/commits/\($0)" } + [
            "GET contents/docs/page.json?ref=\(commits.last!)",
            "GET contents/docs/links.json?ref=\(commits.last!)",
        ]
    }

    @Test("After a lost answer, finds the pair in its commit though the branch moves during the inspection")
    func lostAnswer() async throws {
        let (server, app, reviewed) = try await setUp()
        try await saveLosingAnswer(server, app, reviewed: reviewed, .answerLost)
        let saved = await server.head
        await server.afterReads([[Consumer.page: theirPage], [:], [Consumer.links: theirLinks]])

        guard case .pair(let commit) = try await app.inspect(new, reviewed: reviewed) else { Issue.record("Not found"); return }

        #expect(commit.sha == saved)
        #expect(commit.parentSHAs == [reviewed])
        #expect(await server.head != saved)
        #expect(await log(server) == inspection([saved]))
    }

    @Test("After a lost answer, finds the pair below later commits")
    func lostAnswerThenOthers() async throws {
        let (server, app, reviewed) = try await setUp()
        try await saveLosingAnswer(server, app, reviewed: reviewed, .answerLost)
        let saved = await server.head
        let second = await server.push([Consumer.links: theirLinks])
        let third = await server.push([Consumer.page: theirPage])

        guard case .pair(let commit) = try await app.inspect(new, reviewed: reviewed) else { Issue.record("Not found"); return }

        #expect(commit.sha == saved)
        #expect(await log(server) == inspection([third, second, saved]))
    }

    @Test("An unmoved branch doesn't rule out that the commit still lands")
    func lateCommit() async throws {
        let (server, app, reviewed) = try await setUp()
        try await saveLosingAnswer(server, app, reviewed: reviewed, .requestLost)

        #expect(try await app.inspect(new, reviewed: reviewed) == .unmoved)
        #expect(await log(server) == ["GET git/ref/heads/main"])

        try await server.deliverLate()
        await server.forgetRequests()
        guard case .pair(let commit) = try await app.inspect(new, reviewed: reviewed) else { Issue.record("Not found"); return }
        #expect(await log(server) == inspection([commit.sha]))
    }

    /// Someone else's commits after a request that never arrived.
    enum Others: CaseIterable {
        case unrelatedFile, samePageOnly, sameLinksOnly, samePairInTwoCommits
    }

    @Test("A moved branch or a matching file doesn't show that the pair was committed", arguments: Others.allCases)
    func othersCommitted(others: Others) async throws {
        let (server, app, reviewed) = try await setUp()
        try await saveLosingAnswer(server, app, reviewed: reviewed, .requestLost)
        let first: String
        var read: [String] = []
        switch others {
        case .unrelatedFile: first = await server.push(["README.md": Data()])
        case .samePageOnly: first = await server.push([Consumer.page: new.page])
        case .sameLinksOnly: first = await server.push([Consumer.links: new.links])
        case .samePairInTwoCommits:
            first = await server.push([Consumer.page: new.page])
            read = [await server.push([Consumer.links: new.links])]
        }

        guard case .otherContent(let commit) = try await app.inspect(new, reviewed: reviewed) else {
            Issue.record("Took someone else's commit for the pair")
            return
        }
        #expect(commit.sha == first)
        #expect(await log(server) == inspection(read + [first]))
    }

    @Test("Equal bytes on the reviewed commit don't show who committed them")
    func samePairByOthers() async throws {
        let (server, app, reviewed) = try await setUp()
        try await saveLosingAnswer(server, app, reviewed: reviewed, .requestLost)
        let theirs = await server.push([Consumer.page: new.page, Consumer.links: new.links])

        guard case .pair(let commit) = try await app.inspect(new, reviewed: reviewed) else { Issue.record("Not found"); return }

        // The pair is there. Only the message tells that it isn't this save's commit.
        #expect(commit.sha == theirs)
        #expect(commit.message == "Theirs")
        #expect(await log(server) == inspection([theirs]))
    }

    @Test("Stays unresolved without a commit directly on the reviewed one", arguments: [true, false])
    func unresolved(rewritten: Bool) async throws {
        let (server, app, reviewed) = try await setUp()
        try await saveLosingAnswer(server, app, reviewed: reviewed, .answerLost)
        if rewritten {
            await server.rewrite([Consumer.page: new.page, Consumer.links: new.links])
        } else {
            for _ in 0..<5 { await server.push([:]) }
        }

        #expect(try await app.inspect(new, reviewed: reviewed) == .unresolved)
        #expect(await server.requests.count == (rewritten ? 2 : 6))
        #expect(await server.posts.isEmpty)
    }
}
