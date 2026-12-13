// SPDX-License-Identifier: Apache-2.0
#if canImport(Security)
import Foundation
import Security

/// A ``GitHubCredentialStore`` in the keychain, available on Apple platforms.
///
/// The credential is a generic password item, readable after the device's
/// first unlock and never synced to other devices.
public struct KeychainCredentialStore: GitHubCredentialStore {
    /// The item's service, usually the app's bundle identifier plus a suffix.
    public let service: String
    /// The item's account, to keep several credentials apart.
    public let account: String

    /// Creates a store.
    ///
    /// - Parameters:
    ///   - service: The item's service, such as
    ///     `io.github.thorfuchs.CodeDocs.GitHub`.
    ///   - account: The item's account.
    public init(service: String, account: String = "default") {
        self.service = service
        self.account = account
    }

    /// Reads the credential.
    ///
    /// - Returns: The credential, or `nil` if there's no item.
    /// - Throws: ``KeychainError`` if the keychain refuses, or a decoding
    ///   error for an item this package didn't write.
    public func load() async throws -> GitHubStoredCredential? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw KeychainError(status: status) }
        return try GitHubJSON.decode(GitHubStoredCredential.self, from: data)
    }

    /// Writes the credential, replacing an existing item.
    ///
    /// - Parameter credential: The credential.
    /// - Throws: ``KeychainError`` if the keychain refuses.
    public func save(_ credential: GitHubStoredCredential) async throws {
        let data = try GitHubJSON.encode(credential)
        let attributes: [String: Any] = [kSecValueData as String: data]
        var status = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = baseQuery
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    /// Deletes the item, if any.
    ///
    /// - Throws: ``KeychainError`` if the keychain refuses.
    public func delete() async throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}

/// A keychain call that failed.
public struct KeychainError: Error, Hashable, Sendable, CustomStringConvertible {
    /// The `OSStatus` the keychain returned.
    public let status: Int32

    /// Creates an error.
    ///
    /// - Parameter status: The `OSStatus`.
    public init(status: Int32) {
        self.status = status
    }

    /// The keychain's message for the status.
    public var description: String {
        let message = SecCopyErrorMessageString(status, nil) as String?
        return "Keychain error \(status)" + (message.map { ": \($0)" } ?? "")
    }
}
#endif
