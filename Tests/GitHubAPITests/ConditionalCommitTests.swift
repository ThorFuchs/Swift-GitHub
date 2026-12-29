// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import GitHubAPI

/// A one-time event that tests wait for, without timing.
private actor Signal {
    private var fired = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if !fired { await withCheckedContinuation { waiters.append($0) } }
    }

    func fire() {
        fired = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}

/// A branch behind GitHub's `createCommitOnBranch`. It holds the first
/// writer's request until the second one's is under way too, and the second
/// one's until the first has its commit.
private actor BranchServer: HTTPTransport {
    private(set) var head: String
    private(set) var files: [String: Data]
    private(set) var requests: [HTTPRequest] = []
    private let secondArrived = Signal()
    private let firstCommitted = Signal()
    private let firstPath: String

    init(head: String, files: [String: Data], firstPath: String) {
        self.head = head
        self.files = files
        self.firstPath = firstPath
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        requests.append(request)
        let input = try commitInput(of: request)
        let changes = try #require(input["fileChanges"] as? [String: [[String: String]]])
        let isFirst = changes["additions"]?.contains { $0["path"] == firstPath } == true
        if isFirst {
            await secondArrived.wait()
        } else {
            await secondArrived.fire()
            await firstCommitted.wait()
        }
        let expected = try #require(input["expectedHeadOid"] as? String)
        guard expected == head else { return .json(ConditionalCommitTests.staleAnswer(expected)) }
        for addition in changes["additions"] ?? [] {
            files[addition["path"]!] = Data(base64Encoded: addition["contents"]!)
        }
        head = ConditionalCommitTests.newHead
        if isFirst { await firstCommitted.fire() }
        return .json(ConditionalCommitTests.answer(sha: head))
    }
}

/// Holds one request until its task is cancelled, then returns an answer or
/// fails as `URLSession` or a cancelled Swift task does.
private actor HeldTransport: HTTPTransport {
    private let result: Result<HTTPResponse, any Error>
    private(set) var requests = 0
    let arrived = Signal()

    init(_ result: Result<HTTPResponse, any Error>) { self.result = result }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        requests += 1
        await arrived.fire()
        let cancelled = Signal()
        await withTaskCancellationHandler {
            await cancelled.wait()
        } onCancel: {
            Task { await cancelled.fire() }
        }
        return try result.get()
    }
}

private struct FailingProvider: GitHubCredentialProvider {
    struct Failure: Error {}
    func token() async throws -> GitHubToken? { throw Failure() }
}

private func commitInput(of request: HTTPRequest) throws -> [String: Any] {
    let body = try JSONSerialization.jsonObject(with: try #require(request.body)) as? [String: Any]
    let variables = try #require(body?["variables"] as? [String: Any])
    return try #require(variables["input"] as? [String: Any])
}

@Suite("Conditional commits", .timeLimit(.minutes(1)))
struct ConditionalCommitTests {
    static let head = String(repeating: "a", count: 40)
    static let newHead = String(repeating: "b", count: 40)

    static func answer(sha: String, branch: String = "main") -> String {
        #"{"data":{"createCommitOnBranch":{"commit":{"oid":"\#(sha)"},"ref":{"name":"\#(branch)"}}}}"#
    }

    static func staleAnswer(_ expected: String) -> String {
        #"""
        {"data":{"createCommitOnBranch":null},"errors":[{"type":"STALE_DATA","path":["createCommitOnBranch"],
         "message":"Expected branch to point to \"\#(expected)\" but it did not.  Pull and try again."}]}
        """#
    }

    private func commit(
        _ transport: any HTTPTransport,
        configuration: GitHubConfiguration = .githubDotCom,
        branch: String = "main",
        expectedHeadSHA: String = head,
        message: String = "Update the report",
        changes: [GitHubFileChange] = [.write(path: "report.md", content: Data("new".utf8))]
    ) async throws -> GitHubBranchCommit {
        try await GitHubClient(token: GitHubToken("secret"), configuration: configuration, transport: transport).commitFiles(
            owner: "octocat", repository: "Hello-World", branch: branch,
            expectedHeadSHA: expectedHeadSHA, message: message, changes: changes
        )
    }

    /// The error of a commit answered with `response`, after exactly one request.
    private func failure(_ response: HTTPResponse) async throws -> any Error {
        let transport = MockTransport([response])
        let error = await #expect(throws: (any Error).self) { _ = try await commit(transport) }
        #expect(await transport.requests.count == 1)
        return try #require(error)
    }

    @Test("Sends several changes, the expected commit and the message in one request")
    func request() async throws {
        let transport = MockTransport([.json(Self.answer(sha: Self.newHead, branch: "feature/x"))])

        let result = try await commit(transport, branch: "refs/heads/feature/x", message: "Headline\n\nMore\ntext\n", changes: [
            .write(path: "docs/new.md", content: Data("hello world\n".utf8)),
            .write(path: "image.bin", content: Data([0, 255])),
            .delete(path: "old.md"),
        ])

        #expect(result == GitHubBranchCommit(sha: Self.newHead, branch: "feature/x"))
        let requests = await transport.requests
        #expect(requests.count == 1)
        let request = try #require(requests.first)
        #expect(request.method == .post)
        #expect(request.url.absoluteString == "https://api.github.com/graphql")
        #expect(request.headers["Authorization"] == "Bearer secret")
        #expect(request.bodyText?.contains("secret") == false)
        let body = try JSONSerialization.jsonObject(with: try #require(request.body)) as? [String: Any]
        #expect((body?["query"] as? String)?.contains("createCommitOnBranch(input: $input)") == true)
        let expected = #"""
        {"input":{"branch":{"repositoryNameWithOwner":"octocat/Hello-World","branchName":"feature/x"},
         "expectedHeadOid":"\#(Self.head)","message":{"headline":"Headline","body":"More\ntext"},
         "fileChanges":{"additions":[{"path":"docs/new.md","contents":"aGVsbG8gd29ybGQK"},
          {"path":"image.bin","contents":"AP8="}],"deletions":[{"path":"old.md"}]}}}
        """#
        let variables = try JSONSerialization.jsonObject(with: Data(expected.utf8)) as? NSDictionary
        #expect(body?["variables"] as? NSDictionary == variables)
    }

    @Test("Refuses the second writer on the same commit, though it edits another file")
    func twoWriters() async throws {
        let server = BranchServer(
            head: Self.head, files: ["report.md": Data("old".utf8), "rules.json": Data("{}".utf8)], firstPath: "rules.json"
        )

        async let first = commit(server, changes: [.write(path: "rules.json", content: Data("[]".utf8))])
        async let second = commit(server, changes: [.write(path: "report.md", content: Data("new".utf8))])

        #expect(try await first.sha == Self.newHead)
        do {
            _ = try await second
            Issue.record("The second writer must not commit")
        } catch GitHubCommitError.staleHead(let expected, _) {
            #expect(expected == Self.head)
        }
        let requests = await server.requests
        #expect(requests.count == 2)
        #expect(try requests.map { try commitInput(of: $0)["expectedHeadOid"] as? String } == [Self.head, Self.head])
        #expect(await server.head == Self.newHead)
        #expect(await server.files == ["report.md": Data("old".utf8), "rules.json": Data("[]".utf8)])
    }

    @Test("Recognizes a branch that moved during the ref update")
    func lateStaleHead() async throws {
        let error = try await failure(.json(#"""
        {"data":{"createCommitOnBranch":null},"errors":[{"type":"UNPROCESSABLE","message":"refs/heads/main: is at \#(Self.newHead) but expected \#(Self.head)"}]}
        """#))
        guard case GitHubCommitError.staleHead(Self.head, _) = error else { Issue.record(error); return }
    }

    static let refusals: [(String, String?)] = [
        (#"{"data":{"createCommitOnBranch":null},"errors":[{"type":"UNPROCESSABLE","message":"Protected branch update failed"}]}"#, "UNPROCESSABLE"),
        (#"{"data":{"createCommitOnBranch":null},"errors":[{"type":"FORBIDDEN","message":"Resource not accessible"}]}"#, "FORBIDDEN"),
        (#"{"data":{"createCommitOnBranch":null},"errors":[{"type":"NOT_FOUND","message":"No such branch"}]}"#, "NOT_FOUND"),
        (#"{"errors":[{"message":"Field doesn't exist","extensions":{"code":"undefinedField"}}]}"#, nil),
    ]

    @Test("Reports a confirmed refusal in a successful response", arguments: refusals)
    func refused(json: String, type: String?) async throws {
        let error = try await failure(.json(json))
        guard case GitHubCommitError.rejected(type, _) = error else { Issue.record(error); return }
        #expect((error as? GitHubCommitError)?.needsReadback == false)
    }

    static let unclear: [String] = [
        #"{"data":{"createCommitOnBranch":null},"errors":[{"message":"main is at x but expected y"}]}"#,
        #"{"data":{"createCommitOnBranch":null},"errors":[{"message":"Something went wrong while executing your query"}]}"#,
        #"{"errors":[{"message":"Something went wrong while executing your query"}]}"#,
        #"{"data":{"createCommitOnBranch":{"commit":{"oid":"\#(newHead)"},"ref":null}},"errors":[{"type":"FORBIDDEN","message":"No access to ref"}]}"#,
        #"{"data":{"createCommitOnBranch":{"commit":null,"ref":{"name":"main"}}}}"#,
        #"{"data":{"createCommitOnBranch":{"commit":{"oid":""},"ref":{"name":"main"}}}}"#,
        #"{"data":{"createCommitOnBranch":{"commit":{"oid":"\#(head)"},"ref":{"name":"main"}}}}"#,
        #"{"data":{"createCommitOnBranch":{"commit":{"oid":"\#(newHead)"},"ref":null}}}"#,
        #"{"data":{"createCommitOnBranch":{"commit":{"oid":"\#(newHead)"},"ref":{"name":"other"}}}}"#,
        #"{"data":{"createCommitOnBranch":null}}"#,
        #"{"data":null}"#,
        "{}", "", "<html>",
    ]

    @Test("Never makes up a commit from an unclear answer", arguments: unclear)
    func unclearAnswer(json: String) async throws {
        let error = try await failure(.json(json))
        guard case GitHubCommitError.outcomeUnknown(.unclearAnswer) = error else { Issue.record(error); return }
        #expect((error as? GitHubCommitError)?.needsReadback == true)
    }

    @Test("Keeps the client's errors for refused requests", arguments: [
        (401, GitHubError.unauthorized(message: "No")), (403, .forbidden(message: "No")), (404, .notFound(message: "No")),
        (422, .validationFailed(message: "No")), (413, .http(statusCode: 413, message: "No")),
    ])
    func httpRefusal(status: Int, expected: GitHubError) async throws {
        #expect(try await failure(.json(#"{"message":"No"}"#, status: status)) as? GitHubError == expected)
    }

    @Test("Reports a rate limit inside a successful response")
    func rateLimit() async throws {
        let error = try await failure(.json(
            #"{"errors":[{"type":"RATE_LIMITED","message":"API rate limit exceeded"}]}"#, headers: ["Retry-After": "60"]
        ))
        #expect(error as? GitHubError == .rateLimited(rateLimit: nil, retryAfter: .seconds(60)))
    }

    @Test("Treats server errors as an unknown outcome", arguments: [408, 500, 502, 504])
    func serverError(status: Int) async throws {
        let error = try await failure(.json("{}", status: status))
        guard case GitHubCommitError.outcomeUnknown(.noAnswer(let cause)) = error else { Issue.record(error); return }
        #expect(cause as? GitHubError == .http(statusCode: status, message: nil))
    }

    @Test("Treats a lost acknowledgement as an unknown outcome and doesn't retry")
    func lostAcknowledgement() async throws {
        let transport = LostResponseTransport()
        let error = await #expect(throws: GitHubCommitError.self) { _ = try await commit(transport) }
        guard case .outcomeUnknown(.noAnswer(let cause)) = error else { Issue.record("\(String(describing: error))"); return }
        #expect((cause as? URLError)?.code == .networkConnectionLost)
        #expect(await transport.requests.count == 1)
    }

    @Test("Cancelling before the request throws CancellationError and sends nothing")
    func cancelledBefore() async throws {
        let transport = MockTransport([.json(Self.answer(sha: Self.newHead))])
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await commit(transport)
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(await transport.requests.isEmpty)
    }

    @Test("Cancelling during the request passes the transport's cancellation through", arguments: [true, false])
    func cancelledDuring(asURLError: Bool) async throws {
        let cancellation: any Error = asURLError ? URLError(.cancelled) : CancellationError()
        let transport = HeldTransport(.failure(cancellation))
        let task = Task { try await commit(transport) }
        await transport.arrived.wait()
        task.cancel()
        let error = await #expect(throws: (any Error).self) { _ = try await task.value }
        #expect(asURLError ? (error as? URLError)?.code == .cancelled : error is CancellationError)
        #expect(await transport.requests == 1)
    }

    @Test("Returns a confirmed commit even if the task was cancelled meanwhile")
    func cancelledAfterAnswer() async throws {
        let transport = HeldTransport(.success(.json(Self.answer(sha: Self.newHead))))
        let task = Task { try await commit(transport) }
        await transport.arrived.wait()
        task.cancel()
        #expect(try await task.value.sha == Self.newHead)
    }

    @Test("Passes a credential error through without sending")
    func credentialError() async throws {
        let transport = MockTransport([])
        let client = GitHubClient(credentials: FailingProvider(), transport: transport)
        await #expect(throws: FailingProvider.Failure.self) {
            _ = try await client.commitFiles(
                owner: "octocat", repository: "Hello-World", branch: "main", expectedHeadSHA: Self.head,
                message: "x", changes: [.delete(path: "a")]
            )
        }
        #expect(await transport.requests.isEmpty)
    }

    static let invalid: [(String, String, String, [GitHubFileChange])] = [
        ("", head, "x", [.delete(path: "a")]),
        ("main", "abc1234", "x", [.delete(path: "a")]),
        ("main", "main", "x", [.delete(path: "a")]),
        ("main", head, "\nbody", [.delete(path: "a")]),
        ("main", head, "x", []),
        ("main", head, "x", [.delete(path: "/a")]),
        ("main", head, "x", [.delete(path: "a/../b")]),
        ("main", head, "x", [.delete(path: "")]),
        ("main", head, "x", [.delete(path: "a"), .write(path: "a", content: Data())]),
        ("main", head, "x", [.write(path: "a", content: Data()), .write(path: "a/b/c", content: Data())]),
        ("main", head, "x", [.delete(path: "a/b"), .delete(path: "a")]),
        ("main", head, "x", (0...GitHubClient.maximumCommitChanges).map { .delete(path: "\($0)") }),
        ("main", head, "x", [.write(path: "a", content: Data(count: GitHubClient.maximumCommitContentSize + 1))]),
    ]

    @Test("Refuses invalid arguments without sending", arguments: invalid.indices)
    func invalidArguments(index: Int) async throws {
        let (branch, head, message, changes) = Self.invalid[index]
        let transport = MockTransport([])
        let error = await #expect(throws: GitHubCommitError.self) {
            _ = try await commit(transport, branch: branch, expectedHeadSHA: head, message: message, changes: changes)
        }
        guard case .invalidRequest = error else { Issue.record("\(String(describing: error))"); return }
        #expect(await transport.requests.isEmpty)
    }

    @Test("Allows replacing a file by a directory")
    func fileToDirectory() async throws {
        let transport = MockTransport([.json(Self.answer(sha: Self.newHead))])
        _ = try await commit(transport, changes: [.delete(path: "a"), .write(path: "a/b", content: Data())])
        #expect(await transport.requests.count == 1)
    }

    @Test("Finds the GraphQL endpoint of known hosts only", arguments: [
        ("https://api.github.com", "https://api.github.com/graphql"),
        ("https://api.octo.ghe.com/", "https://api.octo.ghe.com/graphql"),
        ("https://ghe.example.com/api/v3/", "https://ghe.example.com/api/graphql"),
        ("https://proxy.example.com/github", nil),
        ("https://proxy.example.com", nil),
        ("https://api.github.com.example.com", nil),
    ] as [(String, String?)])
    func endpoints(root: String, expected: String?) async throws {
        let transport = MockTransport([.json(Self.answer(sha: Self.newHead))])
        let configuration = GitHubConfiguration(apiBaseURL: URL(string: root)!, webBaseURL: URL(string: "https://example.com")!)
        if let expected {
            _ = try await commit(transport, configuration: configuration)
            #expect(await transport.requests.map(\.url.absoluteString) == [expected])
        } else {
            let error = await #expect(throws: GitHubCommitError.self) {
                _ = try await commit(transport, configuration: configuration)
            }
            guard case .unsupportedHost = error else { Issue.record("\(String(describing: error))"); return }
            #expect(await transport.requests.isEmpty)
        }
    }
}
