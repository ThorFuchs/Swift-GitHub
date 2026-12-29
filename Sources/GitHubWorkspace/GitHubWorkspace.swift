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
/// the changes; ``update()`` and ``resolve(_:with:)`` settle the conflict.
public actor GitHubWorkspace {
    /// The client for all requests.
    public nonisolated let client: GitHubClient
    /// The unpublished edits and the commit they start from.
    public private(set) var changeset: Changeset
    /// Trees by SHA. Git objects never change, so entries never go stale.
    private var trees: [String: GitHubTree] = [:]
    /// Tells this workspace's ``WorkspaceFileVersion`` values from others'.
    private nonisolated let identity = UUID()
    /// The last generation handed out; it only grows.
    private var generation: UInt64 = 0
    /// The generation of the last change to the base commit.
    private var baseGeneration: UInt64 = 0
    /// The generation of each path's last local change since the base changed.
    private var pathGenerations: [String: UInt64] = [:]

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
            // Also changed files that the base commit no longer has, because
            // someone else deleted them.
            guard let change = changeset[path], case .write(let data) = change.kind else { continue }
            exists = true
            let rest = path.dropFirst(prefix.count)
            if let slash = rest.firstIndex(of: "/") {
                let name = String(rest[..<slash])
                if result[name] == nil {
                    result[name] = WorkspaceEntry(
                        name: name, path: prefix + name, kind: .directory, status: .containsChanges, size: nil
                    )
                }
            } else if result[String(rest)] == nil {
                result[String(rest)] = WorkspaceEntry(
                    name: String(rest), path: path, kind: .file, status: .added, size: data.count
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
        let base = try await editingBase(of: path)
        changeset.record(PendingChange(path: path, kind: .write(content), baseBlobSHA: base.sha, baseMode: base.mode))
        advance(path)
    }

    /// Deletes a file.
    ///
    /// - Parameter path: The file's path from the repository root.
    /// - Throws: ``GitHubWorkspaceError/notFound(_:)`` if there's no such
    ///   file, ``GitHubWorkspaceError/notAFile(_:)`` for a directory,
    ///   `GitHubError`, or the transport's error.
    public func delete(_ path: String) async throws {
        let path = try WorkspacePath.normalize(path)
        let base = try await editingBase(of: path)
        if base.sha == nil, changeset[path] == nil {
            throw GitHubWorkspaceError.notFound(path)
        }
        changeset.record(PendingChange(path: path, kind: .delete, baseBlobSHA: base.sha, baseMode: base.mode))
        advance(path)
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
        guard let path = try? WorkspacePath.normalize(path), changeset[path] != nil else { return }
        changeset.discard(path)
        advance(path)
    }

    /// Drops all unpublished changes.
    public func discardAllChanges() {
        let paths = changeset.paths
        changeset.discardAll()
        advance(paths)
    }

    // MARK: - Conditional editing

    /// The version of a file in this workspace, without reading it.
    ///
    /// Pair it with content you already have, or use ``observe(_:)`` to read
    /// both together.
    ///
    /// - Parameter path: The file's path from the repository root.
    /// - Returns: The current version.
    /// - Throws: ``GitHubWorkspaceError/invalidPath(_:)``.
    public func version(of path: String) throws -> WorkspaceFileVersion {
        currentVersion(of: try WorkspacePath.normalize(path))
    }

    /// Reads a file and its version together.
    ///
    /// A missing or deleted file has `nil` content and still has a version,
    /// so a later write expecting it creates the file only if no one else
    /// did in the meantime.
    ///
    /// - Parameter path: The file's path from the repository root.
    /// - Returns: The content and the version it belongs to.
    /// - Throws: ``GitHubWorkspaceError/notAFile(_:)`` for a directory,
    ///   ``GitHubWorkspaceError/invalidPath(_:)``, `CancellationError`,
    ///   `GitHubError`, or the transport's error.
    public func observe(_ path: String) async throws -> WorkspaceFile {
        let path = try WorkspacePath.normalize(path)
        while true {
            let version = currentVersion(of: path)
            let content: Data?
            do {
                content = try await contents(of: path)
            } catch GitHubWorkspaceError.notFound {
                content = nil
            }
            try Task.checkCancellation()
            // An edit while the content loaded: read again.
            if version == currentVersion(of: path) {
                return WorkspaceFile(path: path, content: content, version: version)
            }
        }
    }

    /// Sets a file's content if it's still at the expected version.
    ///
    /// The version is checked after the last suspension, right before the
    /// changeset changes, so an older save can't replace a newer one.
    ///
    /// - Parameters:
    ///   - content: The new content.
    ///   - path: The file's path from the repository root.
    ///   - version: The version the content is based on.
    /// - Returns: The file's new version.
    /// - Throws: ``WorkspaceVersionConflict`` if the file changed since
    ///   `version` or `version` is from another workspace or path,
    ///   `CancellationError`, and the errors of ``write(_:to:)``. Nothing
    ///   changes then.
    @discardableResult
    public func write(
        _ content: Data, to path: String, expecting version: WorkspaceFileVersion
    ) async throws -> WorkspaceFileVersion {
        let path = try WorkspacePath.normalize(path)
        try check(version, for: path)
        let base = try await editingBase(of: path)
        try Task.checkCancellation()
        try check(version, for: path)
        changeset.record(PendingChange(path: path, kind: .write(content), baseBlobSHA: base.sha, baseMode: base.mode))
        advance(path)
        return currentVersion(of: path)
    }

    /// Deletes a file if it's still at the expected version.
    ///
    /// - Parameters:
    ///   - path: The file's path from the repository root.
    ///   - version: The version the deletion is based on.
    /// - Returns: The path's new version.
    /// - Throws: ``WorkspaceVersionConflict`` if the file changed since
    ///   `version` or `version` is from another workspace or path,
    ///   `CancellationError`, and the errors of ``delete(_:)``. Nothing
    ///   changes then.
    @discardableResult
    public func delete(_ path: String, expecting version: WorkspaceFileVersion) async throws -> WorkspaceFileVersion {
        let path = try WorkspacePath.normalize(path)
        try check(version, for: path)
        let base = try await editingBase(of: path)
        try Task.checkCancellation()
        try check(version, for: path)
        if base.sha == nil, changeset[path] == nil {
            throw GitHubWorkspaceError.notFound(path)
        }
        changeset.record(PendingChange(path: path, kind: .delete, baseBlobSHA: base.sha, baseMode: base.mode))
        advance(path)
        return currentVersion(of: path)
    }

    /// Drops the unpublished change to a file if it's still at the expected
    /// version.
    ///
    /// Without a change, nothing happens and the version stays the same.
    ///
    /// - Parameters:
    ///   - path: The file's path from the repository root.
    ///   - version: The version the discard is based on.
    /// - Returns: The path's new version.
    /// - Throws: ``WorkspaceVersionConflict`` if the file changed since
    ///   `version` or `version` is from another workspace or path,
    ///   ``GitHubWorkspaceError/invalidPath(_:)``, or `CancellationError`.
    ///   Nothing changes then.
    @discardableResult
    public func discardChanges(to path: String, expecting version: WorkspaceFileVersion) throws -> WorkspaceFileVersion {
        let path = try WorkspacePath.normalize(path)
        try Task.checkCancellation()
        try check(version, for: path)
        if changeset[path] != nil {
            changeset.discard(path)
            advance(path)
        }
        return currentVersion(of: path)
    }

    // MARK: - Updating and resolving conflicts

    /// Moves the workspace to the branch's current commit and keeps the
    /// unpublished changes.
    ///
    /// Files you didn't change then read as they are on the branch now. Changes
    /// to files that someone else changed too stay pending and are returned as
    /// conflicts, with all three versions. Until you settle them with
    /// ``resolve(_:with:)`` or ``discardChanges(to:)``, publishing throws
    /// ``GitHubWorkspaceError/conflict(paths:)``. Changes that the branch
    /// already contains are dropped.
    ///
    /// Nothing is sent to the branch. Call it again at any time, such as after
    /// reopening a saved changeset, to get the remaining conflicts. It waits
    /// for a running publish. If the base commit moved, every path gets a new
    /// ``WorkspaceFileVersion``.
    ///
    /// - Returns: The conflicts, sorted by path; empty if there are none.
    /// - Throws: `CancellationError`, `GitHubError`, or the transport's error.
    ///   The workspace doesn't change then.
    @discardableResult
    public func update() async throws -> [WorkspaceConflict] {
        await beginPublishing()
        defer { endPublishing() }
        try Task.checkCancellation()

        let owner = location.owner
        let repository = location.repository
        let head = try await client.branchReference(owner: owner, repository: repository, branch: location.branch).objectSHA
        let commit = try await client.commit(owner: owner, repository: repository, sha: head)

        var blobs: [String: Data] = [:]
        var found: [WorkspaceConflict] = []
        var agreed: [String] = []
        while true {
            // Edits made while loading are compared in another round, which
            // loads only what it doesn't have yet.
            let snapshot = changeset
            found = []
            agreed = []
            for path in snapshot.paths {
                guard let change = snapshot[path] else { continue }
                let current = try await entry(at: path, under: commit.treeSHA)
                let isFile = current == nil || current?.kind == .blob
                if isFile, current?.sha == change.baseBlobSHA { continue }

                var versions: [String: Data] = [:]
                for sha in [change.baseBlobSHA, isFile ? current?.sha : nil].compactMap({ $0 }) {
                    if blobs[sha] == nil {
                        blobs[sha] = try await client.blob(owner: owner, repository: repository, sha: sha).content
                    }
                    versions[sha] = blobs[sha]
                }
                var local: Data?
                if case .write(let content) = change.kind { local = content }
                let remote = isFile ? current.flatMap { versions[$0.sha] } : nil
                if isFile, local == remote {
                    agreed.append(path)
                    continue
                }
                found.append(WorkspaceConflict(
                    path: path, base: change.baseBlobSHA.flatMap { versions[$0] }, local: local, remote: remote,
                    isRemoteFile: isFile, remoteCommitSHA: commit.sha,
                    version: currentVersion(of: path), remoteBlobSHA: isFile ? current?.sha : nil,
                    remoteMode: isFile ? current?.mode : nil
                ))
            }
            try Task.checkCancellation()
            if snapshot == changeset { break }
        }

        // No suspension from here on.
        let moved = changeset.baseCommitSHA != commit.sha
        changeset.baseCommitSHA = commit.sha
        changeset.baseTreeSHA = commit.treeSHA
        for path in agreed { changeset.discard(path) }
        if moved { advanceBase() } else { advance(agreed) }
        return found.map { conflict in
            var conflict = conflict
            conflict.version = currentVersion(of: conflict.path)
            return conflict
        }
    }

    /// Settles a conflict with the content the file should get.
    ///
    /// Pass the merged content, ``WorkspaceConflict/local`` to keep your
    /// version, or ``WorkspaceConflict/remote`` to take the branch's. The
    /// result is a pending change based on the version you compared with, so
    /// if someone changes the file once more, publishing reports a new
    /// conflict. Nothing is sent to GitHub.
    ///
    /// - Parameters:
    ///   - conflict: A conflict from ``update()``.
    ///   - content: The file's content; `nil` to delete it.
    /// - Returns: The file's new version.
    /// - Throws: ``WorkspaceVersionConflict`` if the file changed in the
    ///   workspace or the workspace moved since `conflict` was found,
    ///   ``GitHubWorkspaceError/notAFile(_:)`` if the branch has a directory
    ///   or submodule at the path, or `CancellationError`. Nothing changes
    ///   then.
    @discardableResult
    public func resolve(_ conflict: WorkspaceConflict, with content: Data?) throws -> WorkspaceFileVersion {
        let path = conflict.path
        try Task.checkCancellation()
        try check(conflict.version, for: path)
        guard conflict.isRemoteFile else { throw GitHubWorkspaceError.notAFile(path) }
        if content == conflict.remote {
            changeset.discard(path)
        } else {
            changeset.record(PendingChange(
                path: path, kind: content.map { .write($0) } ?? .delete,
                baseBlobSHA: conflict.remoteBlobSHA,
                baseMode: conflict.remoteMode ?? changeset[path]?.baseMode
            ))
        }
        advance(path)
        return currentVersion(of: path)
    }

    // MARK: - Publishing

    /// Publishes the changes as one commit.
    ///
    /// The commit's parent is the branch's current commit, which may be newer
    /// than the base commit. If someone changed one of the same files in the
    /// meantime, nothing is published.
    ///
    /// The commit contains the changes as they were when publishing started.
    /// Edits made while it runs stay in the changeset, based on the new
    /// commit; changes that were published and not edited since are removed.
    /// Afterwards the workspace is on the target branch at the new commit.
    /// Calls wait for each other, so one publish never includes what another
    /// is still uploading.
    ///
    /// Cancelling before the branch moves throws `CancellationError` and
    /// keeps the changes. Once the branch moved, publishing finishes.
    ///
    /// - Parameters:
    ///   - message: The commit message.
    ///   - target: The branch to publish to.
    /// - Returns: The commit and, if requested, the pull request.
    /// - Throws: ``GitHubWorkspaceError/nothingToPublish``,
    ///   ``GitHubWorkspaceError/conflict(paths:)`` with the files changed on
    ///   both sides, ``GitHubWorkspaceError/branchKeepsMoving`` if the branch
    ///   moved during three attempts, ``PullRequestFailure`` if the commit is
    ///   on its new branch but the pull request couldn't be opened,
    ///   `CancellationError`, `GitHubError`, or the transport's error.
    public func publish(message: String, to target: PublishTarget = .currentBranch) async throws -> PublishResult {
        await beginPublishing()
        defer { endPublishing() }
        try Task.checkCancellation()

        guard !changeset.isEmpty else { throw GitHubWorkspaceError.nothingToPublish }
        let owner = location.owner
        let repository = location.repository
        let branch = location.branch
        let baseCommitSHA = changeset.baseCommitSHA
        let pending = changeset.paths.compactMap { changeset[$0] }
        let generations = Dictionary(uniqueKeysWithValues: pending.map { ($0.path, currentVersion(of: $0.path).generation) })

        // Upload the content once; the blobs stay valid across attempts.
        var blobs: [String: String] = [:]
        for change in pending {
            if case .write(let data) = change.kind {
                blobs[change.path] = try await client.createBlob(owner: owner, repository: repository, content: data)
            }
        }

        for _ in 0..<3 {
            let head = try await client.branchReference(owner: owner, repository: repository, branch: branch).objectSHA
            let headCommit = try await client.commit(owner: owner, repository: repository, sha: head)

            var changes: [GitHubTreeChange] = []
            var published: [String: GitHubTree.Entry?] = [:]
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
                    published[change.path] = GitHubTree.Entry(path: change.path, mode: mode, kind: .blob, sha: blobs[change.path]!)
                case .delete:
                    if current != nil {
                        changes.append(.delete(change.path))
                    }
                    published[change.path] = .some(nil)
                }
            }
            guard conflicts.isEmpty else { throw GitHubWorkspaceError.conflict(paths: conflicts) }

            let tree = try await client.createTree(
                owner: owner, repository: repository, baseTreeSHA: headCommit.treeSHA, changes: changes
            )
            let commit = try await client.createCommit(
                owner: owner, repository: repository, message: message, treeSHA: tree, parentSHAs: [head]
            )
            // The last moment to stop: after this, the branch moves.
            try Task.checkCancellation()
            let publication = Publication(
                commit: commit, generations: generations, published: published,
                remoteMoved: head != baseCommitSHA
            )

            switch target {
            case .currentBranch:
                do {
                    _ = try await client.updateBranch(
                        owner: owner, repository: repository, branch: branch, commitSHA: commit.sha
                    )
                } catch GitHubError.validationFailed, GitHubError.conflict {
                    // The branch moved after we read it; try again on its new state.
                    continue
                }
                acknowledge(publication, branch: branch)
                return PublishResult(commitSHA: commit.sha, branch: branch, pullRequest: nil)

            case .newBranch(let name, let pullRequest):
                _ = try await client.createBranch(owner: owner, repository: repository, branch: name, commitSHA: commit.sha)
                acknowledge(publication, branch: name)
                var result = PublishResult(commitSHA: commit.sha, branch: name, pullRequest: nil)
                if let pullRequest {
                    do {
                        result.pullRequest = try await client.createPullRequest(
                            owner: owner, repository: repository,
                            title: pullRequest.title ?? Self.firstLine(of: message),
                            head: name, base: branch,
                            body: pullRequest.body, isDraft: pullRequest.isDraft
                        )
                    } catch {
                        var failure = PullRequestFailure(published: result, baseBranch: branch, error: error)
                        failure.options = PullRequestOptions(
                            title: pullRequest.title ?? Self.firstLine(of: message),
                            body: pullRequest.body, isDraft: pullRequest.isDraft
                        )
                        throw failure
                    }
                }
                return result
            }
        }
        throw GitHubWorkspaceError.branchKeepsMoving
    }

    /// Opens the pull request that a publish couldn't open.
    ///
    /// The failed attempt may have reached GitHub without its answer coming
    /// back. So this looks for the pull request first and opens one only if
    /// there's none, with the title, description and draft state in
    /// ``PullRequestFailure/options``. It makes no commit and doesn't change
    /// the workspace. If it throws, call it again with the same failure.
    ///
    /// - Parameter failure: The failure that ``publish(message:to:)`` threw.
    /// - Returns: What was published, now with its pull request. One that was
    ///   already there can differ from the options, or be closed or merged by
    ///   now; check its `state`.
    /// - Throws: `CancellationError`, `GitHubError`, or the transport's error.
    public func openPullRequest(after failure: PullRequestFailure) async throws -> PublishResult {
        var result = failure.published
        if let existing = try await existingPullRequest(for: failure) {
            result.pullRequest = existing
            return result
        }
        var title = failure.options.title
        if title == nil {
            let commit = try await client.commit(
                owner: location.owner, repository: location.repository, sha: result.commitSHA
            )
            title = Self.firstLine(of: commit.message)
        }
        try Task.checkCancellation()
        do {
            result.pullRequest = try await client.createPullRequest(
                owner: location.owner, repository: location.repository,
                title: title ?? result.branch, head: result.branch, base: failure.baseBranch,
                body: failure.options.body, isDraft: failure.options.isDraft
            )
        } catch let error as GitHubError {
            // GitHub refuses a second one, such as when the first attempt
            // arrived only after the lookup.
            guard case .validationFailed = error, let existing = try await existingPullRequest(for: failure) else {
                throw error
            }
            result.pullRequest = existing
        }
        return result
    }

    /// The open pull request between the failure's branches, or a closed one
    /// for exactly the published commit.
    private func existingPullRequest(for failure: PullRequestFailure) async throws -> GitHubPullRequest? {
        var page: GitHubPage<GitHubPullRequest>? = try await client.pullRequests(
            owner: location.owner, repository: location.repository, state: .all,
            head: failure.published.branch, base: failure.baseBranch
        )
        var closed: GitHubPullRequest?
        while let current = page {
            for pullRequest in current.items
            where pullRequest.headBranch == failure.published.branch && pullRequest.baseBranch == failure.baseBranch {
                if pullRequest.state == "open" { return pullRequest }
                // An older one can be left from a deleted branch of that name.
                if closed == nil, pullRequest.headSHA == failure.published.commitSHA { closed = pullRequest }
            }
            page = try await client.nextPage(after: current)
        }
        return closed
    }

    // MARK: - Internals

    /// What a successful publish committed.
    private struct Publication {
        var commit: GitHubCommit
        /// The generation of each published path when publishing started.
        var generations: [String: UInt64]
        /// Each published path's entry in the commit; `nil` if deleted.
        var published: [String: GitHubTree.Entry?]
        /// Whether the commit builds on others' commits, so files not
        /// published may read differently now.
        var remoteMoved: Bool
    }

    /// Moves to the published commit, keeping edits made while publishing.
    private func acknowledge(_ publication: Publication, branch: String) {
        var location = changeset.location
        location.branch = branch
        var next = Changeset(
            location: location, baseCommitSHA: publication.commit.sha, baseTreeSHA: publication.commit.treeSHA
        )
        for path in changeset.paths {
            guard var change = changeset[path] else { continue }
            if let generation = publication.generations[path], let committed = publication.published[path] {
                // Published as it is now: nothing left to do.
                if currentVersion(of: path).generation == generation { continue }
                // Edited while publishing: now based on what was published.
                change.baseBlobSHA = committed?.sha
                change.baseMode = committed?.mode ?? change.baseMode
            }
            // Other paths keep their base: if someone else changed the file on
            // the branch, the next publish reports the conflict.
            next.record(change)
        }
        changeset = next
        if publication.remoteMoved {
            advanceBase()
        } else {
            advance(Array(publication.generations.keys))
        }
    }

    private var isPublishing = false
    private var publishWaiters: [CheckedContinuation<Void, Never>] = []

    private func beginPublishing() async {
        if isPublishing {
            await withCheckedContinuation { publishWaiters.append($0) }
        } else {
            isPublishing = true
        }
    }

    private func endPublishing() {
        if publishWaiters.isEmpty {
            isPublishing = false
        } else {
            // The next caller takes over without releasing in between.
            publishWaiters.removeFirst().resume()
        }
    }

    // MARK: - Versions

    private func currentVersion(of path: String) -> WorkspaceFileVersion {
        WorkspaceFileVersion(
            workspace: identity, path: path, generation: max(baseGeneration, pathGenerations[path] ?? 0)
        )
    }

    private func check(_ version: WorkspaceFileVersion, for path: String) throws {
        let current = currentVersion(of: path)
        guard version == current else {
            throw WorkspaceVersionConflict(path: path, expected: version, current: current)
        }
    }

    /// Gives paths a new generation after a local change.
    private func advance(_ paths: String...) {
        advance(paths)
    }

    private func advance(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        generation += 1
        for path in paths {
            pathGenerations[path] = generation
        }
    }

    /// Gives every path a new generation after the base commit changed.
    private func advanceBase() {
        generation += 1
        baseGeneration = generation
        pathGenerations = [:]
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
        for changed in changeset.paths where changed.hasPrefix(path + "/") {
            if case .write = changeset[changed]?.kind { return true }
        }
        return try await entry(at: path, under: changeset.baseTreeSHA) != nil
    }

    /// The file at a path in the base commit, or `nil` if there's none.
    private func baseFile(at path: String) async throws -> GitHubTree.Entry? {
        guard let entry = try await entry(at: path, under: changeset.baseTreeSHA) else { return nil }
        guard entry.kind == .blob else { throw GitHubWorkspaceError.notAFile(path) }
        return entry
    }

    /// The file a new edit to a path is based on: the pending change's base if
    /// there is one, otherwise the file in the base commit.
    ///
    /// A pending change keeps its base when the workspace moves to a newer
    /// commit. Taking the newer file instead would hide someone else's change
    /// from the next publish, which would then overwrite it.
    private func editingBase(of path: String) async throws -> (sha: String?, mode: String?) {
        while true {
            if let change = changeset[path] { return (change.baseBlobSHA, change.baseMode) }
            let tree = changeset.baseTreeSHA
            let base = try await baseFile(at: path)
            // Look again if the base or the change appeared while loading.
            if tree == changeset.baseTreeSHA, changeset[path] == nil { return (base?.sha, base?.mode) }
        }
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

/// The commit is on its new branch, but the pull request couldn't be opened.
///
/// The workspace is already on the new branch at the commit, without the
/// published changes. Pass the failure to
/// ``GitHubWorkspace/openPullRequest(after:)`` to try again; publishing again
/// would make another commit.
public struct PullRequestFailure: Error, Sendable {
    /// What was published, without a pull request.
    public var published: PublishResult
    /// The branch the pull request was meant to merge into.
    public var baseBranch: String
    /// Why the pull request couldn't be opened.
    public var error: any Error
    /// The pull request to open. Without a title, it gets the first line of
    /// the commit message.
    public var options = PullRequestOptions()

    /// Creates a failure.
    ///
    /// - Parameters:
    ///   - published: What was published.
    ///   - baseBranch: The branch the pull request was meant to merge into.
    ///   - error: Why the pull request couldn't be opened.
    public init(published: PublishResult, baseBranch: String, error: any Error) {
        self.published = published
        self.baseBranch = baseBranch
        self.error = error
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

/// A file's version in one ``GitHubWorkspace``.
///
/// Every local change to the path, including writes, deletions, moves and
/// discards, and every change of the base commit, such as publishing, gives
/// it a new version. Versions never repeat, so writing the same content back
/// doesn't bring an old version back.
///
/// A version belongs to the workspace instance that made it. It isn't
/// `Codable`: a workspace reopened from a saved ``Changeset`` starts new
/// versions, and versions from before are stale there.
public struct WorkspaceFileVersion: Hashable, Sendable, CustomStringConvertible {
    let workspace: UUID
    /// The file's path from the repository root.
    public let path: String
    let generation: UInt64

    public var description: String {
        "\(path)@\(generation)"
    }
}

/// A file's content together with its version.
public struct WorkspaceFile: Hashable, Sendable {
    /// The path from the repository root.
    public var path: String
    /// The content with the unpublished changes, or `nil` if there's no such
    /// file or it's deleted.
    public var content: Data?
    /// The version the content belongs to.
    public var version: WorkspaceFileVersion

    /// Creates a file.
    ///
    /// - Parameters:
    ///   - path: The path from the repository root.
    ///   - content: The content, or `nil` for no file.
    ///   - version: The version the content belongs to.
    public init(path: String, content: Data?, version: WorkspaceFileVersion) {
        self.path = path
        self.content = content
        self.version = version
    }
}

/// A conditional edit found the file changed since the expected version.
///
/// Nothing changed. Read the file again with
/// ``GitHubWorkspace/observe(_:)`` to decide what to do.
public struct WorkspaceVersionConflict: Error, Hashable, Sendable {
    /// The file's path from the repository root.
    public var path: String
    /// The version the edit expected.
    public var expected: WorkspaceFileVersion
    /// The file's version now.
    public var current: WorkspaceFileVersion

    /// Creates a conflict.
    ///
    /// - Parameters:
    ///   - path: The file's path from the repository root.
    ///   - expected: The version the edit expected.
    ///   - current: The file's version now.
    public init(path: String, expected: WorkspaceFileVersion, current: WorkspaceFileVersion) {
        self.path = path
        self.expected = expected
        self.current = current
    }
}

/// A file changed both in the workspace and on the branch.
///
/// ``GitHubWorkspace/update()`` finds conflicts. Compare or merge the three
/// versions and settle the conflict with
/// ``GitHubWorkspace/resolve(_:with:)``.
public struct WorkspaceConflict: Hashable, Sendable, Identifiable {
    /// The file's path from the repository root.
    public let path: String
    /// The content your change started from, or `nil` if the file didn't exist.
    public let base: Data?
    /// Your content, or `nil` if you deleted the file.
    public let local: Data?
    /// The content at ``remoteCommitSHA``, or `nil` if there's no such file.
    public let remote: Data?
    /// Whether the path is a file on the branch or free for one.
    ///
    /// If `false`, the branch has a directory or submodule there. Save your
    /// content to another path if you need it, then drop this change with
    /// ``GitHubWorkspace/discardChanges(to:)``.
    public let isRemoteFile: Bool
    /// The commit that ``remote`` was read from.
    public let remoteCommitSHA: String
    /// The file's version in the workspace when the conflict was found.
    public internal(set) var version: WorkspaceFileVersion
    let remoteBlobSHA: String?
    let remoteMode: String?

    /// The path.
    public var id: String { path }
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
    /// The changes are kept; ``GitHubWorkspace/update()`` returns the versions
    /// to compare.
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
