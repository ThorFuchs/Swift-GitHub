// SPDX-License-Identifier: Apache-2.0
public import Foundation

/// One page of a list that GitHub returns in pages.
///
/// Pass it to ``GitHubClient/nextPage(after:)`` for the next one, or use
/// ``GitHubClient/allItems(from:limit:)`` to collect several.
public struct GitHubPage<Element: Sendable>: Sendable {
    /// The items on this page.
    public var items: [Element]
    /// The URL of the next page, from the `Link` header.
    public var nextURL: URL?

    /// Creates a page.
    ///
    /// - Parameters:
    ///   - items: The items on this page.
    ///   - nextURL: The URL of the next page, or `nil` on the last page.
    public init(items: [Element], nextURL: URL? = nil) {
        self.items = items
        self.nextURL = nextURL
    }

    /// Whether another page follows.
    public var hasNextPage: Bool {
        nextURL != nil
    }
}

/// Reads RFC 8288 `Link` headers as GitHub sends them.
enum LinkHeader {
    /// The URL with `rel="next"`, if any.
    static func nextURL(in header: String?) -> URL? {
        guard let header else { return nil }
        for link in header.split(separator: ",") {
            let parts = link.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            guard let target = parts.first, target.hasPrefix("<"), target.hasSuffix(">") else { continue }
            let isNext = parts.dropFirst().contains { parameter in
                let pair = parameter.split(separator: "=", maxSplits: 1).map {
                    $0.trimmingCharacters(in: .whitespaces)
                }
                guard pair.count == 2, pair[0].lowercased() == "rel" else { return false }
                let relations = pair[1].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                return relations.split(separator: " ").contains("next")
            }
            if isNext {
                return URL(string: String(target.dropFirst().dropLast()))
            }
        }
        return nil
    }
}
