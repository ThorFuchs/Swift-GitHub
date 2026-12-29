// SPDX-License-Identifier: Apache-2.0
import Foundation
import JSON

/// Reads and writes JSON bodies with Swift-JSON.
enum GitHubJSON {
    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONParser().decode(type, from: data)
        } catch where JSONDiagnostic(error).kind == .cancellation {
            // Swift-JSON stops parsing in a cancelled task; that's not a bad response.
            // Version 1 throws CancellationError, version 2 a JSONFailure.
            throw CancellationError()
        } catch {
            throw GitHubError.invalidResponse("\(T.self): \(error)")
        }
    }

    static func encode<T: Encodable>(_ value: T) throws -> Data {
        do {
            return try JSONWriter().encode(value)
        } catch where JSONDiagnostic(error).kind == .cancellation {
            throw CancellationError()
        }
    }
}

/// GitHub timestamps, such as `2026-12-13T16:53:34Z`.
enum GitHubDate {
    /// Formats a date in UTC with whole seconds.
    static func format(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle())
    }

    static func parse(_ text: String) -> Date? {
        if let date = try? Date.ISO8601FormatStyle().parse(text) {
            return date
        }
        return try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)
    }
}

extension KeyedDecodingContainer {
    /// Decodes a URL from a string; an absent, null or malformed value is `nil`.
    func decodeURLIfPresent(forKey key: Key) throws -> URL? {
        guard let text = try decodeIfPresent(String.self, forKey: key) else { return nil }
        return URL(string: text)
    }

    /// Decodes a URL from a string that must be present and well formed.
    func decodeURL(forKey key: Key) throws -> URL {
        let text = try decode(String.self, forKey: key)
        guard let url = URL(string: text) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: self, debugDescription: "Invalid URL")
        }
        return url
    }

    /// Decodes a GitHub timestamp; an absent or null value is `nil`.
    func decodeDateIfPresent(forKey key: Key) throws -> Date? {
        guard let text = try decodeIfPresent(String.self, forKey: key) else { return nil }
        guard let date = GitHubDate.parse(text) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: self, debugDescription: "Invalid timestamp")
        }
        return date
    }

    /// Decodes a GitHub timestamp that must be present.
    func decodeDate(forKey key: Key) throws -> Date {
        guard let date = try decodeDateIfPresent(forKey: key) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: self, debugDescription: "Missing timestamp")
        }
        return date
    }
}

/// Base64 as GitHub sends it, with line breaks.
enum GitHubBase64 {
    static func decode(_ text: String) -> Data? {
        Data(base64Encoded: text, options: .ignoreUnknownCharacters)
    }
}

/// Percent-encoding for URL path segments and form bodies.
enum PercentEncoding {
    /// Characters left as they are: RFC 3986 unreserved.
    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    static func encode(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? text
    }

    /// Encodes each segment of a slash-separated path, keeping the slashes.
    static func encodePath(_ path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: true)
            .map { encode(String($0)) }
            .joined(separator: "/")
    }

    /// An `application/x-www-form-urlencoded` body.
    static func form(_ fields: [(String, String)]) -> Data {
        Data(fields.map { "\(encode($0.0))=\(encode($0.1))" }.joined(separator: "&").utf8)
    }
}
