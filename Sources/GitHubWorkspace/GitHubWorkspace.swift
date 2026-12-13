// SPDX-License-Identifier: Apache-2.0
public import Foundation
public import GitHubAPI

/// A branch on GitHub that you browse and edit, then publish as one commit.
///
/// The workspace reads files at its base commit and keeps every edit in a
/// ``Changeset`` until ``publish(message:to:)``. Nothing is cloned and
/// nothing reaches GitHub before publishing.
///
/// ```swift
/// let workspace = try await GitHubWorkspace.open(client: client, owner: "ThorFuchs", repository: "notes")
/// let readme = try await workspace.contents(of: "README.md")
/// try await workspace.write(Data("# Notes\n".utf8), to: "README.md")
/// try await workspace.delete("old.md")
/// let result = try await workspace.publish(message: "Update the notes")
/// ```
///
/// If the branch moved since the base commit, publishing builds the commit
/// on the branch's new state, as long as no one else changed the same files.
/// Otherwise it throws ``GitHubWorkspaceError/conflict(paths:)`` and keeps
/// the changes.
public actor GitHubWorkspace {
    /// The client for all requests.
    public nonisolated let client: GitHubClient
    /// The unpublished edits and the commit they start from.
    public private(set) var changeset: Changeset
    /// Trees by SHA. Git objects never change, so entries never go stale.
    private var trees: [String: GitHubTree] = [:]

    /// The branch being edited.
    public var location: RepositoryLocation {
        changeset.location
    }

    /// Opens a branch at its current commit.
    ///
    /// - Parameters:
    ///   - client: The client for all requests.
    ///   - owner: The owner's login.
    ///   - repository: The repository name.
    ///   - branch: The branch; `nil` for the repository's default branch.
    /// - Returns: A workspace without changes.
    /// - Throws: `GitHubError`, or the transport's error.
    public static func open(
        client: GitHubClient,
        owner: String,
        repository: String,
        branch: String? = nil
    ) async throws -> GitHubWorkspace {
        let branchName: String
        if let branch {
            branchName = branch
        } else {
            let details = try await client.repository(owner: owner, name: repository)
            guard let defaultBranch = details.defaultBranch else {
                throw GitHubWorkspaceError.emptyRepository
            }
            branchName = defaultBranch
        }
        let reference = try await client.branchReference(owner: owner, repository: repository, branch: branchName)
        let commit = try await client.commit(owner: owner, repository: repository, sha: reference.objectSHA)
        let location = RepositoryLocation(owner: owner, repository: repository, branch: branchName)
        return GitHubWorkspace(
            client: client,
            changeset: Changeset(location: location, baseCommitSHA: commit.sha, baseTreeSHA: commit.treeSHA)
        )
    }

    /// Reopens a workspace with saved changes.
    ///
    /// - Parameters:
    ///   - client: The client for all requests.
    ///   - changeset: The changeset, such as one restored with
    ///     ``Changeset/init(encoded:)``.
    public init(client: GitHubClient, changeset: Changeset) {
        self.client = client
        self.changeset = changeset
    }

    // MARK: - Reading

    /// Lists a directory as it looks with the unpublished changes.
    ///
    /// - Parameter directory: The directory's path; empty for the root.
    /// - Returns: The entries, directories first, then by name.
    /// - Throws: ``GitHubWorkspaceError/notFound(_:)`` if the directory
    ///   doesn't exist, `GitHubError`, or the transport's error.
    public func entries(in directory: String = "") async throws -> [WorkspaceEntry] {
        let directory = try WorkspacePath.normalize(directory, allowRoot: true)
        var result: [String: WorkspaceEntry] = [:]
        var exists = directory.isEmpty

        if let tree = try await tree(at: directory, under: changeset.baseTreeSHA) {
            exists = true
            for entry in tree.entries {
                let path = WorkspacePath.join(directory, entry.path)
                let kind: WorkspaceEntry.Kind
                switch entry.kind {
                case .tree: kind = .directory
                case .commit: kind = .submodule
                case .blob, nil: kind = entry.mode == "120000" ? .symlink : .file
                }
                var status = WorkspaceEntry.Status.unchanged
                if let change = changeset[path] {
                    if case .delete = change.kind { status = .deleted } else { status = .modified }
                } else if kind == .directory, changeset.paths.contains(where: { $0.hasPrefix(path + "/") }) {
                    status = .containsChanges
                }
                result[entry.path] = WorkspaceEntry(name: entry.path, path: path, kind: kind, status: status, size: entry.size)
            }
        }

        // Files added below this directory, and directories they create.
        let prefix = directory.isEmpty ? "" : directory + "/"
        for path in changeset.paths where path.hasPrefix(prefix) {
            guard let change = changeset[path], change.isAddition else { continue }
            exists = true
            let rest = path.dropFirst(prefix.count)
            if let slash = rest.firstIndex(of: "/") {
                let name = String(rest[..<slash])
                if result[name] == nil {
                    result[name] = WorkspaceEntry(
                        name: name, path: prefix + name, kind: .directory, status: .containsChanges, size: nil
                    )
                }
            } else {
                var size: Int?
                if case .write(let data) = change.kind { size = data.count }
                result[String(rest)] = WorkspaceEntry(
                    name: String(rest), path: path, kind: .file, status: .added, size: size
                )
            }
        }

        guard exists else { throw GitHubWorkspaceError.notFound(directory) }
        return result.values.sorted { lhs, rhs in
            if (lhs.kind == .directory) != (rhs.kind == .directory) {
                return lhs.kind == .directory
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    /// Returns a file's content, with its unpublished change if any.
    ///
    /// - Parameter path: The file's path from the repository root.
    /// - Returns: The content.
    /// - Throws: ``GitHubWorkspaceError/notFound(_:)`` if there's no such
    ///   file, ``GitHubWorkspaceError/notAFile(_:)`` for a directory,
    ///   `GitHubError`, or the transport's error.
    public func contents(of path: String) async throws -> Data {
        let path = try WorkspacePath.normalize(path)
        if let change = changeset[path] {
            switch change.kind {
            case .write(let data): return data
            case .delete: throw GitHubWorkspaceError.notFound(path)
            }
        }
        guard let entry = try await entry(at: path, under: changeset.baseTreeSHA) else {
            throw GitHubWorkspaceError.notFound(path)
        }
        guard entry.kind == .blob else { throw GitHubWorkspaceError.notAFile(path) }
        return try await client.blob(owner: location.owner, repository: location.repository, sha: entry.sha).content
    }

    // MARK: - Editing

    /// Sets a file's content, creating the file if needed.
    ///
    /// - Parameters:
    ///   - content: The new content.
    ///   - path: The file's path from the repository root.
    /// - Throws: ``GitHubWorkspaceError/notAFile(_:)`` if the path is a
    ///   directory, ``GitHubWorkspaceError/invalidPath(_:)``, `GitHubError`,
    ///   or the transport's error.
    public func write(_ content: Data, to path: String) async throws {
        let path = try WorkspacePath.normalize(path)
        let base = try await baseFile(at: path)
        changeset.record(PendingChange(path: path, kind: .write(content), baseBlobSHA: base?.sha, baseMode: base?.mode))
    }

    /// Deletes a file.
    ///
    /// - Parameter path: The file's path from the repository root.
    /// - Throws: ``GitHubWorkspaceError/notFound(_:)`` if there's no such
    ///   file, ``GitHubWorkspaceError/notAFile(_:)`` for a directory,
    ///   `GitHubError`, or the transport's error.
    public func delete(_ path: String) async throws {
        let path = try WorkspacePath.normalize(path)
        let base = try await baseFile(at: path)
        if base == nil, changeset[path] == nil {
            throw GitHubWorkspaceError.notFound(path)
        }
        changeset.record(PendingChange(path: path, kind: .delete, baseBlobSHA: base?.sha, baseMode: base?.mode))
    }

    /// Moves a file: writes its content to the new path and deletes the old one.
    ///
    /// - Parameters:
    ///   - source: The file's current path.
    ///   - destination: Its new path.
    /// - Throws: ``GitHubWorkspaceError/alreadyExists(_:)`` if the destination
    ///   exists, the errors of ``contents(of:)``, `GitHubError`, or the
    ///   transport's error.
    public func move(_ source: String, to destination: String) async throws {
        let source = try WorkspacePath.normalize(source)
        let destination = try WorkspacePath.normalize(destination)
        guard source != destination else { return }
        if try await exists(destination) {
            throw GitHubWorkspaceError.alreadyExists(destination)
        }
        let content = try await contents(of: source)
        var mode = changeset[source]?.baseMode
        if mode == nil, changeset[source] == nil {
            mode = try await baseFile(at: source)?.mode
        }
        try await write(content, to: destination)
        // A moved executable stays executable.
        if let mode, var change = changeset[destination], change.baseMode == nil {
            change.baseMode = mode
            changeset.record(change)
        }
        try await delete(source)
    }

    /// Drops the unpublished change to a file.
    ///
    /// - Parameter path: The file's path from the repository root.
    public func discardChanges(to path: String) {
        guard let path = try? WorkspacePath.normalize(path) else { return }
        changeset.discard(path)
    }

    /// Drops all unpublished changes.
    public func discardAllChanges() {
        changeset.discardAll()
    }

    // MARK: - Publishing

    /// Publishes the changes as one commit.
    ///
    /// The commit's parent is the branch's current commit, which may be newer
    /// than the base commit. If someone changed one of the same files in the
    /// meantime, nothing is published.
    ///
    /// After publishing, the workspace is on the target branch at the new
    /// commit, without changes.
    ///
    /// - Parameters:
    ///   - message: The commit message.
    ///   - target: The branch to publish to.
    /// - Returns: The commit and, if requested, the pull request.
    /// - Throws: ``GitHubWorkspaceError/nothingToPublish``,
    ///   ``GitHubWorkspaceError/conflict(paths:)`` with the files changed on
    ///   both sides, ``GitHubWorkspaceError/branchKeepsMoving`` if the branch
    ///   moved during three attempts, `GitHubError`, or the transport's error.
    public func publish(message: String, to target: PublishTarget = .currentBranch) async throws -> PublishResult {
        guard !changeset.isEmpty else { throw GitHubWorkspaceError.nothingToPublish }
        let owner = location.owner
        let repository = location.repository
        let pending = changeset.paths.compactMap { changeset[$0] }

        // Upload the content once; the blobs stay valid across attempts.
        var blobs: [String: String] = [:]
        for change in pending {
            if case .write(let data) = change.kind {
                blobs[change.path] = try await client.createBlob(owner: owner, repository: repository, content: data)
            }
        }

        for _ in 0..<3 {
            let head = try await client.branchReference(owner: owner, repository: repository, branch: location.branch).objectSHA
            let headCommit = try await client.commit(owner: owner, repository: repository, sha: head)

            var changes: [GitHubTreeChange] = []
            var conflicts: [String] = []
            for change in pending {
                let current = try await entry(at: change.path, under: headCommit.treeSHA)
                let currentSHA = current?.kind == .blob ? current?.sha : nil
                if currentSHA != change.baseBlobSHA || (current != nil && current?.kind != .blob) {
                    conflicts.append(change.path)
                    continue
                }
                switch change.kind {
                case .write:
                    let mode = current?.mode ?? change.baseMode ?? "100644"
                    changes.append(.write(change.path, blobSHA: blobs[change.path]!, mode: mode))
                case .delete:
                    if current != nil {
                        changes.append(.delete(change.path))
                    }
                }
            }
            guard conflicts.isEmpty else { throw GitHubWorkspaceError.conflict(paths: conflicts) }

            let tree = try await client.createTree(
                owner: owner, repository: repository, baseTreeSHA: headCommit.treeSHA, changes: changes
            )
            let commit = try await client.createCommit(
                owner: owner, repository: repository, message: message, treeSHA: tree, parentSHAs: [head]
            )

            switch target {
            case .currentBranch:
                do {
                    _ = try await client.updateBranch(
                        owner: owner, repository: repository, branch: location.branch, commitSHA: commit.sha
                    )
                } catch GitHubError.validationFailed, GitHubError.conflict {
                    // The branch moved after we read it; try again on its new state.
                    continue
                }
                finish(at: commit, branch: location.branch)
                return PublishResult(commitSHA: commit.sha, branch: location.branch, pullRequest: nil)

            case .newBranch(let name, let pullRequest):
                let baseBranch = location.branch
                _ = try await client.createBranch(owner: owner, repository: repository, branch: name, commitSHA: commit.sha)
                finish(at: commit, branch: name)
                var opened: GitHubPullRequest?
                if let pullRequest {
                    opened = try await client.createPullRequest(
                        owner: owner, repository: repository,
                        title: pullRequest.title ?? Self.firstLine(of: message),
                        head: name, base: baseBranch,
                        body: pullRequest.body, isDraft: pullRequest.isDraft
                    )
                }
                return PublishResult(commitSHA: commit.sha, branch: name, pullRequest: opened)
            }
        }
        throw GitHubWorkspaceError.branchKeepsMoving
    }

    // MARK: - Internals

    private func finish(at commit: GitHubCommit, branch: String) {
        var location = changeset.location
        location.branch = branch
        changeset = Changeset(location: location, baseCommitSHA: commit.sha, baseTreeSHA: commit.treeSHA)
    }

    private static func firstLine(of message: String) -> String {
        String(message.prefix { $0 != "\n" && $0 != "\r" })
    }

    /// Whether a path is a file or directory, with the unpublished changes.
    private func exists(_ path: String) async throws -> Bool {
        if let change = changeset[path] {
            if case .delete = change.kind { return false }
            return true
        }
        if changeset.paths.contains(where: { $0.hasPrefix(path + "/") && changeset[$0]?.isAddition == true }) {
            return true
        }
        return try await entry(at: path, under: changeset.baseTreeSHA) != nil
    }

    /// The file at a path in the base commit, or `nil` if there's none.
    private func baseFile(at path: String) async throws -> GitHubTree.Entry? {
        guard let entry = try await entry(at: path, under: changeset.baseTreeSHA) else { return nil }
        guard entry.kind == .blob else { throw GitHubWorkspaceError.notAFile(path) }
        return entry
    }

    private func loadTree(_ sha: String) async throws -> GitHubTree {
        if let tree = trees[sha] { return tree }
        let tree = try await client.tree(owner: location.owner, repository: location.repository, sha: sha)
        trees[sha] = tree
        return tree
    }

    /// The entry at a path below a root tree, loading one tree per directory.
    private func entry(at path: String, under rootSHA: String) async throws -> GitHubTree.Entry? {
        var tree = try await loadTree(rootSHA)
        let components = path.split(separator: "/").map(String.init)
        for (index, component) in components.enumerated() {
            guard let entry = tree.entries.first(where: { $0.path == component }) else { return nil }
            if index == components.count - 1 { return entry }
            guard entry.kind == .tree else { return nil }
            tree = try await loadTree(entry.sha)
        }
        return nil
    }

    /// The tree of a directory below a root tree, or `nil` if it isn't one.
    private func tree(at directory: String, under rootSHA: String) async throws -> GitHubTree? {
        if directory.isEmpty { return try await loadTree(rootSHA) }
        guard let entry = try await entry(at: directory, under: rootSHA), entry.kind == .tree else { return nil }
        return try await loadTree(entry.sha)
    }
}

/// Where ``GitHubWorkspace/publish(message:to:)`` puts the commit.
public enum PublishTarget: Hashable, Sendable {
    /// Moves the workspace's branch to the new commit.
    case currentBranch
    /// Creates a branch at the new commit and, if given, opens a pull request
    /// from it into the workspace's branch.
    case newBranch(String, pullRequest: PullRequestOptions?)
}

/// The pull request to open when publishing to a new branch.
public struct PullRequestOptions: Hashable, Sendable {
    /// The title; `nil` for the commit message's first line.
    public var title: String?
    /// The description.
    public var body: String?
    /// Whether to open it as a draft.
    public var isDraft: Bool

    /// Creates options.
    ///
    /// - Parameters:
    ///   - title: The title; `nil` for the commit message's first line.
    ///   - body: The description.
    ///   - isDraft: Whether to open it as a draft.
    public init(title: String? = nil, body: String? = nil, isDraft: Bool = false) {
        self.title = title
        self.body = body
        self.isDraft = isDraft
    }
}

/// What ``GitHubWorkspace/publish(message:to:)`` created.
public struct PublishResult: Hashable, Sendable {
    /// The new commit.
    public var commitSHA: String
    /// The branch that now points to it.
    public var branch: String
    /// The pull request, if one was opened.
    public var pullRequest: GitHubPullRequest?

    /// Creates a result.
    ///
    /// - Parameters:
    ///   - commitSHA: The new commit.
    ///   - branch: The branch that points to it.
    ///   - pullRequest: The pull request, if one was opened.
    public init(commitSHA: String, branch: String, pullRequest: GitHubPullRequest?) {
        self.commitSHA = commitSHA
        self.branch = branch
        self.pullRequest = pullRequest
    }
}

/// A file or directory in a ``GitHubWorkspace``.
public struct WorkspaceEntry: Hashable, Sendable, Identifiable {
    /// What an entry is.
    public enum Kind: Hashable, Sendable {
        /// A file.
        case file
        /// A directory.
        case directory
        /// A symbolic link.
        case symlink
        /// A Git submodule.
        case submodule
    }

    /// How the unpublished changes affect an entry.
    public enum Status: Hashable, Sendable {
        /// Not changed.
        case unchanged
        /// A new file.
        case added
        /// A changed file.
        case modified
        /// A deleted file; it stays listed until published.
        case deleted
        /// A directory with changed files below it.
        case containsChanges
    }

    /// The name.
    public var name: String
    /// The path from the repository root; also the identity.
    public var path: String
    /// What it is.
    public var kind: Kind
    /// How the changes affect it.
    public var status: Status
    /// The size in bytes, for files.
    public var size: Int?

    /// The path.
    public var id: String { path }

    /// Creates an entry.
    ///
    /// - Parameters:
    ///   - name: The name.
    ///   - path: The path from the repository root.
    ///   - kind: What it is.
    ///   - status: How the changes affect it.
    ///   - size: The size in bytes.
    public init(name: String, path: String, kind: Kind, status: Status, size: Int?) {
        self.name = name
        self.path = path
        self.kind = kind
        self.status = status
        self.size = size
    }
}

/// An error from a ``GitHubWorkspace``.
public enum GitHubWorkspaceError: Error, Hashable, Sendable {
    /// No file or directory at the path.
    case notFound(String)
    /// The path is a directory or submodule, not a file.
    case notAFile(String)
    /// A file or directory already exists at the path.
    case alreadyExists(String)
    /// The path is empty or contains `.` or `..`.
    case invalidPath(String)
    /// There are no changes.
    case nothingToPublish
    /// Someone else changed these files on the branch since the base commit.
    /// The changes are kept.
    case conflict(paths: [String])
    /// The branch moved during every publishing attempt.
    case branchKeepsMoving
    /// The repository has no branches yet.
    case emptyRepository
}

/// Repository paths: slash-separated, without leading or trailing slashes.
enum WorkspacePath {
    static func normalize(_ path: String, allowRoot: Bool = false) throws -> String {
        let components = path.split(separator: "/", omittingEmptySubsequences: true)
        if components.isEmpty {
            if allowRoot { return "" }
            throw GitHubWorkspaceError.invalidPath(path)
        }
        if components.contains(where: { $0 == "." || $0 == ".." }) {
            throw GitHubWorkspaceError.invalidPath(path)
        }
        return components.joined(separator: "/")
    }

    static func join(_ directory: String, _ name: String) -> String {
        directory.isEmpty ? name : directory + "/" + name
    }
}
