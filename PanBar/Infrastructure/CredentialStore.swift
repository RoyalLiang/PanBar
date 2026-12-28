import Foundation
import Security

enum CredentialStore {
    enum Account: String {
        case finnhub = "Finnhub"
        case analysis = "RemoteAnalysis.v1"
    }

    private static func query(_ account: Account) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Bundle.main.bundleIdentifier ?? "app.panbar.PanBar",
         kSecAttrAccount as String: account.rawValue]
    }

    static func read(_ account: Account = .finnhub) throws -> String? {
        var request = query(account)
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ key: String, for account: Account = .finnhub) throws {
        let query = Self.query(account)
        let status: OSStatus
        if key.isEmpty {
            status = SecItemDelete(query as CFDictionary)
            if status == errSecItemNotFound { return }
        } else {
            let fields = [kSecValueData as String: Data(key.utf8)]
            let update = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
            if update == errSecItemNotFound {
                var item = query
                item[kSecValueData as String] = Data(key.utf8)
                status = SecItemAdd(item as CFDictionary, nil)
            } else { status = update }
        }
        if status != errSecSuccess { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
}
