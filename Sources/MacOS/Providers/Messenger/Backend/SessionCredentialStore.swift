import Foundation
import Security

struct StoredSessionCredentials: Codable, Sendable {
    let platform: String
    let cookies: [String: String]
    let nativeSession: StoredNativeSession?
    let accountID: String?
}

struct StoredNativeSession: Codable, Sendable {
    let accessToken: String
    let appID: String
    let deviceID: String
    let familyDeviceID: String
    let machineID: String?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case appID = "app_id"
        case deviceID = "device_id"
        case familyDeviceID = "family_device_id"
        case machineID = "machine_id"
    }
}

enum SessionCredentialStore {
    private static let service = Bundle.main.bundleIdentifier ?? "com.local.messengernative"
    private static let account = "messenger-session-cookies"

    static func load() -> StoredSessionCredentials? {
        try? loadChecked()
    }

    static func loadChecked(provider: MessagingProviderID = .messenger) throws -> StoredSessionCredentials? {
        var query = baseQuery(provider: provider)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError.operationFailed(status) }
        guard let data = result as? Data else { throw KeychainError.operationFailed(errSecDecode) }
        if let session = try? JSONDecoder().decode(StoredSessionCredentials.self, from: data) {
            return session
        }
        if let oldCookies = try? JSONDecoder().decode([String: String].self, from: data) {
            return StoredSessionCredentials(platform: "messenger", cookies: oldCookies, nativeSession: nil, accountID: nil)
        }
        throw KeychainError.operationFailed(errSecDecode)
    }

    static func save(
        _ cookies: [String: String],
        platform: String = "messenger",
        nativeSession: StoredNativeSession? = nil,
        accountID: String? = nil,
        provider: MessagingProviderID = .messenger
    ) throws {
        let data = try JSONEncoder().encode(StoredSessionCredentials(
            platform: platform,
            cookies: cookies,
            nativeSession: nativeSession,
            accountID: accountID
        ))
        let update: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(baseQuery(provider: provider) as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var insert = baseQuery(provider: provider)
            insert[kSecValueData as String] = data
            insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(insert as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw KeychainError.operationFailed(addStatus) }
        } else if status != errSecSuccess {
            throw KeychainError.operationFailed(status)
        }
    }

    static func delete(provider: MessagingProviderID = .messenger) {
        SecItemDelete(baseQuery(provider: provider) as CFDictionary)
    }

    private static func baseQuery(provider: MessagingProviderID) -> [String: Any] {
        let keychainAccount: String
        switch provider {
        case .messenger: keychainAccount = account
        case .instagram: keychainAccount = "instagram-session-cookies"
        case .zalo: keychainAccount = "zalo-session"
        case .telegram: keychainAccount = "telegram-session"
        case .whatsapp: keychainAccount = "whatsapp-session"
        }
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: keychainAccount
        ]
    }
}

enum BackendDatabaseKeyStore {
    private static let service = Bundle.main.bundleIdentifier ?? "com.local.messengernative"
    private static let account = "local-database-encryption-key"
    private static let keyLength = 32

    static func loadOrCreate() throws -> Data {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let key = result as? Data, key.count == keyLength {
            return key
        }
        guard status == errSecItemNotFound else {
            if status == errSecSuccess {
                throw KeychainError.operationFailed(errSecDecode)
            }
            throw KeychainError.operationFailed(status)
        }

        var key = Data(count: keyLength)
        let randomStatus = key.withUnsafeMutableBytes { bytes in
            SecRandomCopyBytes(kSecRandomDefault, keyLength, bytes.baseAddress!)
        }
        guard randomStatus == errSecSuccess else { throw KeychainError.operationFailed(randomStatus) }
        var insert = baseQuery
        insert[kSecValueData as String] = key
        insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = SecItemAdd(insert as CFDictionary, nil)
        if addStatus == errSecDuplicateItem { return try loadOrCreate() }
        guard addStatus == errSecSuccess else { throw KeychainError.operationFailed(addStatus) }
        return key
    }

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }
}

private enum KeychainError: LocalizedError {
    case operationFailed(OSStatus)

    var errorDescription: String? {
        switch self {
        case .operationFailed(let status):
            return "Could not read or save the Messenger session in Keychain (status \(status))."
        }
    }
}
