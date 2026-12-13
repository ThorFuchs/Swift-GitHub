// SPDX-License-Identifier: Apache-2.0
public import Foundation
import JSON

/// A branch of a repository on GitHub.
public struct RepositoryLocation: Codable, Hashable, Sendable {
    /// The owner's login.
    public var owner: String
    /// The repository name.
    public var repository: String
    /// The branch name.
    public var branch: String

    /// Creates a location.
    ///
    /// - Parameters:
    ///   - owner: The owner's login.
    ///   - repository: The repository name.
    ///   - branch: The branch name.
    public init(owner: String, repository: String, branch: String) {
        self.owner = owner
        self.repository = repository
        self.branch = branch
    }
}

/// An unpublished change to one file.
public struct PendingChange: Codable, Hashable, Sendable {
    /// What happens to the file.
    public enum Kind: Codable, Hashable, Sendable {
        /// The file gets this content; it's new if ``PendingChange/baseBlobSHA`` is `nil`.
        case write(Data)
        /// The file is deleted.
        case delete
    }

    /// The path from the repository root.
    public var path: String
    /// What happens to the file.
    public var kind: Kind
    /// The file's blob SHA at the base commit, or `nil` if it didn't exist.
    ///
    /// Publishing compares it with the branch's current file to find
    /// conflicts.
    public var baseBlobSHA: String?
    /// The mode to keep, such as `100755` for an executable: the file's mode
    /// at the base commit, or for a moved file its source's; `nil` for a new
    /// file.
    public var baseMode: String?

    /// Creates a change.
    ///
    /// - Parameters:
    ///   - path: The path from the repository root.
    ///   - kind: What happens to the file.
    ///   - baseBlobSHA: The file's blob SHA at the base commit.
    ///   - baseMode: The file's mode at the base commit.
    public init(path: String, kind: Kind, baseBlobSHA: String?, baseMode: String? = nil) {
        self.path = path
        self.kind = kind
        self.baseBlobSHA = baseBlobSHA
        self.baseMode = baseMode
    }

    /// Whether the file didn't exist at the base commit.
    public var isAddition: Bool {
        baseBlobSHA == nil
    }
}

/// Edits to a branch that aren't published yet.
///
/// It records the commit the edits started from, so they can be published
/// later, after the branch moved, and checked for conflicts. Save it with
/// ``encoded()`` to keep unpublished work across launches.
public struct Changeset: Codable, Hashable, Sendable {
    /// The branch the edits are for.
    public var location: RepositoryLocation
    /// The commit the edits started from.
    public var baseCommitSHA: String
    /// That commit's root tree.
    public var baseTreeSHA: String
    /// The changes, by path.
    public private(set) var changes: [String: PendingChange]

    /// Creates an empty changeset.
    ///
    /// - Parameters:
    ///   - location: The branch the edits are for.
    ///   - baseCommitSHA: The commit the edits start from.
    ///   - baseTreeSHA: That commit's root tree.
    public init(location: RepositoryLocation, baseCommitSHA: String, baseTreeSHA: String) {
        self.location = location
        self.baseCommitSHA = baseCommitSHA
        self.baseTreeSHA = baseTreeSHA
        changes = [:]
    }

    /// Whether there's nothing to publish.
    public var isEmpty: Bool {
        changes.isEmpty
    }

    /// The changed paths, sorted.
    public var paths: [String] {
        changes.keys.sorted()
    }

    /// The change to a path, if any.
    ///
    /// - Parameter path: The path from the repository root.
    public subscript(path: String) -> PendingChange? {
        changes[path]
    }

    /// Records a change, replacing an earlier one to the same path.
    ///
    /// Deleting a file that didn't exist at the base commit removes its
    /// change instead.
    ///
    /// - Parameter change: The change.
    public mutating func record(_ change: PendingChange) {
        if case .delete = change.kind, change.isAddition {
            changes[change.path] = nil
        } else {
            changes[change.path] = change
        }
    }

    /// Drops the change to a path.
    ///
    /// - Parameter path: The path from the repository root.
    public mutating func discard(_ path: String) {
        changes[path] = nil
    }

    /// Drops all changes.
    public mutating func discardAll() {
        changes = [:]
    }

    /// Encodes the changeset as JSON, to save it.
    ///
    /// - Returns: UTF-8 JSON.
    /// - Throws: An encoding error.
    public func encoded() throws -> Data {
        try JSONWriter().encode(self)
    }

    /// Decodes a changeset saved with ``encoded()``.
    ///
    /// - Parameter data: UTF-8 JSON.
    /// - Throws: A decoding error if the data isn't a saved changeset.
    public init(encoded data: Data) throws {
        self = try JSONParser().decode(Changeset.self, from: data)
    }
}
