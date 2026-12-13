// SPDX-License-Identifier: Apache-2.0
public import Foundation

/// What the contents endpoint returns for a path: a file or a directory.
public enum GitHubContents: Decodable, Hashable, Sendable {
    /// A file, with its content if it's small enough.
    case file(GitHubFile)
    /// A directory's entries.
    case directory([GitHubContentEntry])

    /// Decodes a file object or a directory array.
    ///
    /// - Parameter decoder: The decoder.
    /// - Throws: `DecodingError` if the JSON is neither.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let entries = try? container.decode([GitHubContentEntry].self) {
            self = .directory(entries)
        } else {
            self = .file(try container.decode(GitHubFile.self))
        }
    }
}

/// An entry in a directory listing.
public struct GitHubContentEntry: Decodable, Hashable, Sendable {
    /// What an entry is.
    public enum Kind: String, Decodable, Hashable, Sendable {
        /// A file.
        case file
        /// A directory.
        case directory = "dir"
        /// A symbolic link.
        case symlink
        /// A Git submodule.
        case submodule
    }

    /// The entry's kind, or `nil` for a kind this package doesn't know.
    public var kind: Kind?
    /// The file name.
    public var name: String
    /// The path from the repository root.
    public var path: String
    /// The blob or tree SHA.
    public var sha: String
    /// The size in bytes; 0 for directories.
    public var size: Int

    /// Creates an entry.
    ///
    /// - Parameters:
    ///   - kind: The entry's kind.
    ///   - name: The file name.
    ///   - path: The path from the repository root.
    ///   - sha: The blob or tree SHA.
    ///   - size: The size in bytes.
    public init(kind: Kind?, name: String, path: String, sha: String, size: Int = 0) {
        self.kind = kind
        self.name = name
        self.path = path
        self.sha = sha
        self.size = size
    }

    private enum CodingKeys: String, CodingKey {
        case type, name, path, sha, size
    }

    /// Decodes an entry from the API's JSON.
    ///
    /// - Parameter decoder: The decoder.
    /// - Throws: `DecodingError` if a required field is missing.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decodeIfPresent(String.self, forKey: .type).flatMap(Kind.init(rawValue:))
        name = try container.decode(String.self, forKey: .name)
        path = try container.decode(String.self, forKey: .path)
        sha = try container.decode(String.self, forKey: .sha)
        size = try container.decodeIfPresent(Int.self, forKey: .size) ?? 0
    }
}

/// A file from the contents endpoint.
///
/// GitHub includes the content only for files up to 1 MB. For larger files
/// ``content`` is `nil`; read them with ``GitHubClient/blob(owner:repository:sha:)``,
/// or use ``GitHubClient/fileData(owner:repository:path:ref:)``, which does so.
public struct GitHubFile: Decodable, Hashable, Sendable {
    /// The file name.
    public var name: String
    /// The path from the repository root.
    public var path: String
    /// The blob SHA, needed to update or delete the file.
    public var sha: String
    /// The size in bytes.
    public var size: Int
    /// The content, if GitHub included it.
    public var content: Data?

    /// Creates a file value.
    ///
    /// - Parameters:
    ///   - name: The file name.
    ///   - path: The path from the repository root.
    ///   - sha: The blob SHA.
    ///   - size: The size in bytes.
    ///   - content: The content.
    public init(name: String, path: String, sha: String, size: Int, content: Data?) {
        self.name = name
        self.path = path
        self.sha = sha
        self.size = size
        self.content = content
    }

    private enum CodingKeys: String, CodingKey {
        case type, name, path, sha, size, content, encoding
    }

    /// Decodes a file from the API's JSON.
    ///
    /// - Parameter decoder: The decoder.
    /// - Throws: `DecodingError` if a required field is missing, the object
    ///   isn't a file, or its Base64 content is malformed.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decodeIfPresent(String.self, forKey: .type)
        guard type == nil || type == "file" else {
            throw DecodingError.dataCorruptedError(
                forKey: .type, in: container, debugDescription: "Not a file: \(type ?? "")"
            )
        }
        name = try container.decode(String.self, forKey: .name)
        path = try container.decode(String.self, forKey: .path)
        sha = try container.decode(String.self, forKey: .sha)
        size = try container.decodeIfPresent(Int.self, forKey: .size) ?? 0
        let encoding = try container.decodeIfPresent(String.self, forKey: .encoding)
        let text = try container.decodeIfPresent(String.self, forKey: .content)
        if encoding == "base64", let text, !(text.isEmpty && size > 0) {
            guard let data = GitHubBase64.decode(text) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .content, in: container, debugDescription: "Invalid Base64 content"
                )
            }
            content = data
        } else {
            content = nil
        }
    }
}

/// A Git tree: the entries of a directory at a commit.
public struct GitHubTree: Decodable, Hashable, Sendable {
    /// The tree SHA.
    public var sha: String
    /// The entries; with `recursive`, all paths below the tree.
    public var entries: [Entry]
    /// Whether GitHub left out entries because the tree was too large.
    public var isTruncated: Bool

    /// An entry in a tree.
    public struct Entry: Decodable, Hashable, Sendable {
        /// What an entry is.
        public enum Kind: String, Decodable, Hashable, Sendable {
            /// A file or symbolic link.
            case blob
            /// A directory.
            case tree
            /// A submodule.
            case commit
        }

        /// The path, relative to the requested tree.
        public var path: String
        /// The file mode, such as `100644` or `040000`.
        public var mode: String
        /// The entry's kind, or `nil` for a kind this package doesn't know.
        public var kind: Kind?
        /// The object SHA.
        public var sha: String
        /// The size in bytes, for blobs.
        public var size: Int?

        /// Creates an entry.
        ///
        /// - Parameters:
        ///   - path: The path, relative to the tree.
        ///   - mode: The file mode.
        ///   - kind: The entry's kind.
        ///   - sha: The object SHA.
        ///   - size: The size in bytes, for blobs.
        public init(path: String, mode: String, kind: Kind?, sha: String, size: Int? = nil) {
            self.path = path
            self.mode = mode
            self.kind = kind
            self.sha = sha
            self.size = size
        }

        private enum CodingKeys: String, CodingKey {
            case path, mode, type, sha, size
        }

        /// Decodes an entry from the API's JSON.
        ///
        /// - Parameter decoder: The decoder.
        /// - Throws: `DecodingError` if a required field is missing.
        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            path = try container.decode(String.self, forKey: .path)
            mode = try container.decode(String.self, forKey: .mode)
            kind = try container.decodeIfPresent(String.self, forKey: .type).flatMap(Kind.init(rawValue:))
            sha = try container.decode(String.self, forKey: .sha)
            size = try container.decodeIfPresent(Int.self, forKey: .size)
        }
    }

    /// Creates a tree value.
    ///
    /// - Parameters:
    ///   - sha: The tree SHA.
    ///   - entries: The entries.
    ///   - isTruncated: Whether entries were left out.
    public init(sha: String, entries: [Entry], isTruncated: Bool = false) {
        self.sha = sha
        self.entries = entries
        self.isTruncated = isTruncated
    }

    private enum CodingKeys: String, CodingKey {
        case sha
        case entries = "tree"
        case isTruncated = "truncated"
    }

    /// Decodes a tree from the API's JSON.
    ///
    /// - Parameter decoder: The decoder.
    /// - Throws: `DecodingError` if a required field is missing.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sha = try container.decode(String.self, forKey: .sha)
        entries = try container.decode([Entry].self, forKey: .entries)
        isTruncated = try container.decodeIfPresent(Bool.self, forKey: .isTruncated) ?? false
    }
}

/// A Git blob: a file's content by SHA, up to 100 MB.
public struct GitHubBlob: Decodable, Hashable, Sendable {
    /// The blob SHA.
    public var sha: String
    /// The size in bytes.
    public var size: Int
    /// The content.
    public var content: Data

    /// Creates a blob value.
    ///
    /// - Parameters:
    ///   - sha: The blob SHA.
    ///   - size: The size in bytes.
    ///   - content: The content.
    public init(sha: String, size: Int, content: Data) {
        self.sha = sha
        self.size = size
        self.content = content
    }

    private enum CodingKeys: String, CodingKey {
        case sha, size, content, encoding
    }

    /// Decodes a blob from the API's JSON.
    ///
    /// - Parameter decoder: The decoder.
    /// - Throws: `DecodingError` if a field is missing or the content isn't
    ///   valid Base64 or UTF-8.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sha = try container.decode(String.self, forKey: .sha)
        size = try container.decodeIfPresent(Int.self, forKey: .size) ?? 0
        let text = try container.decode(String.self, forKey: .content)
        let encoding = try container.decodeIfPresent(String.self, forKey: .encoding) ?? "base64"
        switch encoding {
        case "base64":
            guard let data = GitHubBase64.decode(text) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .content, in: container, debugDescription: "Invalid Base64 content"
                )
            }
            content = data
        case "utf-8":
            content = Data(text.utf8)
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .encoding, in: container, debugDescription: "Unknown encoding \(encoding)"
            )
        }
    }
}
