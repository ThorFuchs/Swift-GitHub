// SPDX-License-Identifier: Apache-2.0
public import Foundation

/// A GitHub user or organization account.
public struct GitHubUser: Decodable, Hashable, Sendable, Identifiable {
    /// The account's numeric ID.
    public var id: Int64
    /// The login, such as `octocat`.
    public var login: String
    /// The display name, if set.
    public var name: String?
    /// The avatar image.
    public var avatarURL: URL?
    /// The profile page.
    public var htmlURL: URL?

    /// Creates an account value.
    ///
    /// - Parameters:
    ///   - id: The account's numeric ID.
    ///   - login: The login.
    ///   - name: The display name.
    ///   - avatarURL: The avatar image.
    ///   - htmlURL: The profile page.
    public init(id: Int64, login: String, name: String? = nil, avatarURL: URL? = nil, htmlURL: URL? = nil) {
        self.id = id
        self.login = login
        self.name = name
        self.avatarURL = avatarURL
        self.htmlURL = htmlURL
    }

    private enum CodingKeys: String, CodingKey {
        case id, login, name
        case avatarURL = "avatar_url"
        case htmlURL = "html_url"
    }

    /// Decodes an account from the API's JSON.
    ///
    /// - Parameter decoder: The decoder.
    /// - Throws: `DecodingError` if a required field is missing.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int64.self, forKey: .id)
        login = try container.decode(String.self, forKey: .login)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        avatarURL = try container.decodeURLIfPresent(forKey: .avatarURL)
        htmlURL = try container.decodeURLIfPresent(forKey: .htmlURL)
    }
}
