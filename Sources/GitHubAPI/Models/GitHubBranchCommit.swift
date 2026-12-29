// SPDX-License-Identifier: Apache-2.0
public import Foundation

/// A change to one file for
/// ``GitHubClient/commitFiles(owner:repository:branch:expectedHeadSHA:message:changes:)``.
public enum GitHubFileChange: Hashable, Sendable {
    /// Adds the file or replaces its whole content.
    case write(path: String, content: Data)
    /// Deletes the file, which must exist.
    case delete(path: String)

    /// The path from the repository root.
    public var path: String {
        switch self {
        case .write(let path, _), .delete(let path): path
        }
    }
}

/// A commit that GitHub confirmed on a branch.
public struct GitHubBranchCommit: Hashable, Sendable {
    /// The new commit's SHA.
    public var sha: String
    /// The branch that points to it, without `refs/heads/`.
    public var branch: String

    /// Creates a value.
    ///
    /// - Parameters:
    ///   - sha: The new commit's SHA.
    ///   - branch: The branch that points to it.
    public init(sha: String, branch: String) {
        self.sha = sha
        self.branch = branch
    }
}

/// Why ``GitHubClient/commitFiles(owner:repository:branch:expectedHeadSHA:message:changes:)``
/// returned no commit.
///
/// Only ``outcomeUnknown(_:)`` leaves open whether the commit exists. After
/// every other error, the call didn't change the branch.
public enum GitHubCommitError: Error, Sendable, CustomStringConvertible {
    /// The arguments can't be sent, such as two changes to one path. Nothing
    /// was sent.
    case invalidRequest(String)
    /// The API root in ``GitHubConfiguration`` has no known GraphQL endpoint.
    /// Nothing was sent.
    case unsupportedHost(URL)
    /// The branch no longer points to the expected commit. Read its new state
    /// and review the change again.
    case staleHead(expectedHeadSHA: String, message: String)
    /// GitHub refused the commit, for example because the branch is protected.
    ///
    /// `type` is GitHub's error type, such as `FORBIDDEN`, if it gave one.
    case rejected(type: String?, message: String)
    /// The request was handed to the transport, but no clear answer came back.
    /// The commit may exist: read the branch before you do anything else.
    case outcomeUnknown(UnknownOutcome)

    /// Why it's open whether a commit exists.
    public enum UnknownOutcome: Sendable {
        /// The task was cancelled while the request was under way.
        case cancelled
        /// The transport failed, or GitHub answered with a server error.
        case noAnswer(any Error)
        /// GitHub answered, but the answer neither confirms nor rules out the
        /// commit.
        case unclearAnswer(String)
    }

    /// Whether the branch must be read to learn if the commit exists.
    public var needsReadback: Bool {
        if case .outcomeUnknown = self { true } else { false }
    }

    /// A readable summary.
    public var description: String {
        switch self {
        case .invalidRequest(let reason):
            "Invalid commit request: \(reason)"
        case .unsupportedHost(let url):
            "No known GraphQL endpoint for \(url.absoluteString)"
        case .staleHead(let expected, let message):
            "The branch no longer points to \(expected): \(message)"
        case .rejected(let type, let message):
            "GitHub refused the commit" + (type.map { " (\($0))" } ?? "") + ": \(message)"
        case .outcomeUnknown(.cancelled):
            "Cancelled while the commit was under way; it may exist"
        case .outcomeUnknown(.noAnswer(let error)):
            "No answer to the commit; it may exist: \(error)"
        case .outcomeUnknown(.unclearAnswer(let reason)):
            "Unclear answer to the commit; it may exist: \(reason)"
        }
    }
}
