// SPDX-License-Identifier: Apache-2.0
import Foundation

extension GitHubClient {
    // MARK: - Conditional commits

    /// The most changes ``commitFiles(owner:repository:branch:expectedHeadSHA:message:changes:)``
    /// accepts. It's this library's limit, not GitHub's.
    public static let maximumCommitChanges = 100
    /// The most content in bytes, over all files, that
    /// ``commitFiles(owner:repository:branch:expectedHeadSHA:message:changes:)``
    /// accepts. It's this library's limit, not GitHub's.
    public static let maximumCommitContentSize = 20 * 1024 * 1024

    /// Commits files to a branch only if it still points to a given commit.
    ///
    /// GitHub compares the branch with `expectedHeadSHA` and commits in one
    /// operation. If anyone moved the branch, even by changing an unrelated
    /// file, nothing is committed. The request is sent once: there's no
    /// rebase, no force push and no second attempt on a newer commit.
    ///
    /// The operation can't set file modes. It adds ordinary files; use the Git
    /// data methods for executables, symbolic links and submodules. GitHub
    /// signs the commit and names the token's account as the author.
    ///
    /// See <doc:ConditionalCommits> for conflicts and lost answers.
    ///
    /// - Parameters:
    ///   - owner: The owner's login.
    ///   - repository: The repository name.
    ///   - branch: An existing branch, such as `main`.
    ///   - expectedHeadSHA: The full SHA of the commit the change was
    ///     reviewed on.
    ///   - message: The commit message. Its first line is the headline.
    ///   - changes: The files to write and delete, each path once.
    /// - Returns: The commit that GitHub confirmed.
    /// - Throws: ``GitHubCommitError``; ``GitHubError`` if GitHub refused the
    ///   request with a 4xx status or a rate limit; the credential provider's
    ///   error before anything was sent; and `CancellationError` or the
    ///   transport's cancellation error, unchanged. After
    ///   ``GitHubCommitError/outcomeUnknown(_:)`` or a cancellation, the
    ///   commit may exist: read the branch.
    public func commitFiles(
        owner: String,
        repository: String,
        branch: String,
        expectedHeadSHA: String,
        message: String,
        changes: [GitHubFileChange]
    ) async throws -> GitHubBranchCommit {
        let branch = branch.hasPrefix("refs/heads/") ? String(branch.dropFirst("refs/heads/".count)) : branch
        let mutation = try CommitMutation(
            repository: "\(owner)/\(repository)", branch: branch,
            expectedHeadSHA: expectedHeadSHA, message: message, changes: changes
        )
        guard let url = GraphQLEndpoint.url(for: configuration.apiBaseURL) else {
            throw GitHubCommitError.unsupportedHost(configuration.apiBaseURL)
        }
        let request = try await prepare(.post, url: url, body: GitHubJSON.encode(mutation))
        // The last moment to stop without sending anything.
        try Task.checkCancellation()

        let response: HTTPResponse
        do {
            response = try await dispatch(request)
        } catch let error as GitHubError where error.isRefusal {
            throw error
        } catch let error where error is CancellationError || (error as? URLError)?.code == .cancelled {
            // As everywhere in this client, cancellation passes unchanged.
            throw error
        } catch {
            throw GitHubCommitError.outcomeUnknown(.noAnswer(error))
        }
        // Swift-JSON stops in a cancelled task. The answer is here, so read it
        // in a task of its own rather than lose a confirmed commit.
        let answer = await Task { Result { try GitHubJSON.decode(CommitAnswer.self, from: response.body) } }.value
        switch answer {
        case .success(let answer):
            return try answer.commit(on: branch, expectedHeadSHA: expectedHeadSHA, response: response)
        case .failure(let error):
            throw GitHubCommitError.outcomeUnknown(.unclearAnswer("\(error)"))
        }
    }
}

extension GitHubError {
    /// Whether GitHub answered that it didn't carry out the request.
    fileprivate var isRefusal: Bool {
        switch self {
        case .unauthorized, .notFound, .forbidden, .conflict, .validationFailed, .rateLimited: true
        case .http(let statusCode, _): (400..<500).contains(statusCode) && statusCode != 408
        case .invalidResponse, .deviceFlow: false
        }
    }
}

/// Finds the GraphQL endpoint next to a REST API root.
enum GraphQLEndpoint {
    static func url(for apiBaseURL: URL) -> URL? {
        guard var components = URLComponents(url: apiBaseURL, resolvingAgainstBaseURL: false) else { return nil }
        var path = components.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        switch path {
        case "" where isGitHubCloud(components.host): components.percentEncodedPath = "/graphql"
        case "/api/v3": components.percentEncodedPath = "/api/graphql" // GitHub Enterprise Server
        default: return nil
        }
        return components.url
    }

    /// GitHub.com, or GHE.com with its `api.SUBDOMAIN.ghe.com` hosts.
    private static func isGitHubCloud(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return host == "api.github.com" || (host.hasPrefix("api.") && host.hasSuffix(".ghe.com"))
    }
}

/// The one GraphQL mutation this package sends, with its variables.
private struct CommitMutation: Encodable {
    static let query = """
    mutation($input: CreateCommitOnBranchInput!) { \
    createCommitOnBranch(input: $input) { commit { oid } ref { name } } }
    """

    struct Variables: Encodable {
        var input: Input
    }

    struct Input: Encodable {
        var branch: Branch
        var expectedHeadOid: String
        var message: Message
        var fileChanges: FileChanges
    }

    struct Branch: Encodable {
        var repositoryNameWithOwner: String
        var branchName: String
    }

    struct Message: Encodable {
        var headline: String
        var body: String?
    }

    struct FileChanges: Encodable {
        var additions: [Addition]
        var deletions: [Deletion]
    }

    struct Addition: Encodable {
        var path: String
        var contents: String
    }

    struct Deletion: Encodable {
        var path: String
    }

    var query = Self.query
    var variables: Variables

    init(
        repository: String, branch: String, expectedHeadSHA: String, message: String, changes: [GitHubFileChange]
    ) throws {
        guard !branch.isEmpty else { throw GitHubCommitError.invalidRequest("The branch name is empty") }
        guard CommitSHA.isValid(expectedHeadSHA) else {
            throw GitHubCommitError.invalidRequest("The expected commit isn't a full SHA")
        }
        let lines = message.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        let headline = lines[0].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !headline.isEmpty else { throw GitHubCommitError.invalidRequest("The message's first line is empty") }
        let body = lines.count > 1 ? lines[1].trimmingCharacters(in: .newlines) : ""

        guard !changes.isEmpty else { throw GitHubCommitError.invalidRequest("There are no changes") }
        guard changes.count <= GitHubClient.maximumCommitChanges else {
            throw GitHubCommitError.invalidRequest("More than \(GitHubClient.maximumCommitChanges) changes")
        }
        var paths: Set<String> = []
        var size = 0
        for change in changes {
            let components = change.path.split(separator: "/", omittingEmptySubsequences: false)
            guard components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
                throw GitHubCommitError.invalidRequest("Invalid path \"\(change.path)\"")
            }
            guard paths.insert(change.path).inserted else {
                throw GitHubCommitError.invalidRequest("More than one change to \(change.path)")
            }
            if case .write(_, let content) = change { size += content.count }
        }
        // Two written files, or two deleted ones, can't be file and directory
        // at once. Replacing a file by a directory is a deletion and a write.
        let written = Set(changes.compactMap { if case .write(let path, _) = $0 { path } else { nil } })
        for group in [written, paths.subtracting(written)] {
            for path in group {
                var parent = path[...]
                while let slash = parent.lastIndex(of: "/") {
                    parent = parent[..<slash]
                    guard !group.contains(String(parent)) else {
                        throw GitHubCommitError.invalidRequest("\(parent) can't be a file and the directory of \(path)")
                    }
                }
            }
        }
        guard size <= GitHubClient.maximumCommitContentSize else {
            throw GitHubCommitError.invalidRequest("More than \(GitHubClient.maximumCommitContentSize) bytes of content")
        }

        var files = FileChanges(additions: [], deletions: [])
        for change in changes {
            switch change {
            case .write(let path, let content):
                files.additions.append(Addition(path: path, contents: content.base64EncodedString()))
            case .delete(let path):
                files.deletions.append(Deletion(path: path))
            }
        }
        variables = Variables(input: Input(
            branch: Branch(repositoryNameWithOwner: repository, branchName: branch),
            expectedHeadOid: expectedHeadSHA,
            message: Message(headline: headline, body: body.isEmpty ? nil : body),
            fileChanges: files
        ))
    }
}

private enum CommitSHA {
    /// A full SHA-1 or SHA-256 object name.
    static func isValid(_ text: String) -> Bool {
        (text.utf8.count == 40 || text.utf8.count == 64) && text.utf8.allSatisfy { byte in
            (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
                || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains(byte)
                || (UInt8(ascii: "A")...UInt8(ascii: "F")).contains(byte)
        }
    }
}

/// What GitHub answered to the mutation. GraphQL reports errors with status 200.
private struct CommitAnswer: Decodable, Sendable {
    struct Payload: Decodable, Sendable {
        struct Commit: Decodable, Sendable { var oid: String? }
        struct Ref: Decodable, Sendable { var name: String? }
        var commit: Commit?
        var ref: Ref?
    }

    struct Failure: Decodable, Sendable {
        var type: String?
        var message: String?
        /// Present on errors in the query or its variables.
        var hasExtensions: Bool

        private enum CodingKeys: String, CodingKey {
            case type, message, extensions
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            type = try container.decodeIfPresent(String.self, forKey: .type)
            message = try container.decodeIfPresent(String.self, forKey: .message)
            hasExtensions = container.contains(.extensions)
        }

        /// Whether the comparison with the expected commit failed.
        func isStaleHead(expected: String) -> Bool {
            if type == "STALE_DATA" { return true }
            // The branch moved between GitHub's check and its ref update.
            guard let message else { return false }
            return message.contains("is at ") && message.contains("but expected \(expected)")
        }

        /// GitHub's types for errors raised instead of carrying out a mutation.
        var isRefusal: Bool {
            guard let type else { return false }
            return ["FORBIDDEN", "INSUFFICIENT_SCOPES", "NOT_FOUND", "UNPROCESSABLE"].contains(type)
        }

        var isRateLimit: Bool {
            type == "RATE_LIMITED" || type == "RATE_LIMIT"
        }
    }

    /// Whether the answer has a `data` entry. Without one, GraphQL didn't
    /// start to execute the mutation.
    var hasData: Bool
    var payload: Payload?
    var errors: [Failure]

    private enum CodingKeys: String, CodingKey {
        case data, errors
    }

    private struct DataEntry: Decodable {
        var createCommitOnBranch: Payload?
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hasData = container.contains(.data)
        payload = try container.decodeIfPresent(DataEntry.self, forKey: .data)?.createCommitOnBranch
        errors = try container.decodeIfPresent([Failure].self, forKey: .errors) ?? []
    }

    /// The confirmed commit; anything less throws.
    func commit(on branch: String, expectedHeadSHA: String, response: HTTPResponse) throws -> GitHubBranchCommit {
        guard errors.isEmpty else { throw failure(expectedHeadSHA: expectedHeadSHA, response: response) }
        guard let sha = payload?.commit?.oid, CommitSHA.isValid(sha), sha != expectedHeadSHA else {
            throw GitHubCommitError.outcomeUnknown(.unclearAnswer("The answer names no new commit"))
        }
        guard payload?.ref?.name == branch else {
            throw GitHubCommitError.outcomeUnknown(.unclearAnswer("The answer names commit \(sha), but not the branch"))
        }
        return GitHubBranchCommit(sha: sha, branch: branch)
    }

    private func failure(expectedHeadSHA: String, response: HTTPResponse) -> any Error {
        let message = errors.compactMap(\.message).joined(separator: "; ")
        // Errors next to a result contradict each other.
        guard payload == nil else {
            let sha = payload?.commit?.oid.map { " with commit \($0)" } ?? ""
            return GitHubCommitError.outcomeUnknown(.unclearAnswer("Partial result\(sha): \(message)"))
        }
        if errors.contains(where: { $0.isStaleHead(expected: expectedHeadSHA) }) {
            return GitHubCommitError.staleHead(expectedHeadSHA: expectedHeadSHA, message: message)
        }
        if errors.contains(where: \.isRateLimit) {
            return GitHubError.rateLimited(
                rateLimit: GitHubRateLimit(response: response),
                retryAfter: response.header("retry-after").flatMap { Int($0) }.map { .seconds($0) }
            )
        }
        let neverStarted = !hasData && errors.allSatisfy(\.hasExtensions)
        if errors.allSatisfy(\.isRefusal) || neverStarted {
            return GitHubCommitError.rejected(type: errors.first?.type, message: message)
        }
        return GitHubCommitError.outcomeUnknown(.unclearAnswer(message))
    }
}
