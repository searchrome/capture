import Foundation
import Security

enum Keychain {
    enum Account: String {
        case openRouter = "openrouter-api-key"
        case cookCredits = "cookthis-buyer-token"
    }

    private static func query(_ account: Account) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.sozay.capture",
         kSecAttrAccount as String: account.rawValue]
    }

    static func read(_ account: Account = .openRouter) throws -> String? {
        var request = query(account)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        guard let data = result as? Data, let value = String(data: data, encoding: .utf8) else {
            throw KeychainError(status: errSecDecode)
        }
        return value
    }

    static func save(_ value: String, account: Account = .openRouter) throws {
        let attributes = [kSecValueData as String: Data(value.utf8)]
        var status = SecItemUpdate(query(account) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query(account).merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    static func delete(_ account: Account = .openRouter) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError(status: status)
        }
    }

    struct KeychainError: LocalizedError {
        let status: OSStatus
        var errorDescription: String? {
            switch status {
            case errSecAuthFailed, errSecInteractionNotAllowed:
                return "macOS Keychain could not access the saved AI credential (\(status)). "
                    + "Unlock your login keychain in Keychain Access and retry. If Capture was rebuilt or re-signed, "
                    + "allow the new app access, or enter your API key in Capture Settings and replace the saved key."
            case errSecUserCanceled:
                return "Keychain access was cancelled. Retry and allow Capture to access the saved AI credential."
            default:
                let detail = SecCopyErrorMessageString(status, nil) as String? ?? "Unknown error"
                return "macOS Keychain error (\(status)): \(detail)"
            }
        }
    }
}
