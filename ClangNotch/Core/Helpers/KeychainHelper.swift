import Foundation
import Security

/// 이 앱의 번들 id 아래 로그인 키체인에 문자열을 저장한다. 키마다 계정 하나.
enum KeychainHelper {
    private static let service = Bundle.main.bundleIdentifier ?? "com.clangerror.ClangNotch"

    private static func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: key]
    }

    /// 갱신하지 않고 교체한다: 이 자체 서명 앱의 이전 빌드가 쓴 항목은 갱신할 때 키체인 승인을 요구할 수 있다
    /// (`ClaudeUsageManager.loadMirroredToken` 참고).
    @discardableResult
    static func save(key: String, value: String) -> Bool {
        delete(key: key)
        var item = query(key)
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func load(key: String) -> String? {
        var item = query(key)
        item[kSecReturnData as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func delete(key: String) -> Bool {
        let status = SecItemDelete(query(key) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    static func exists(key: String) -> Bool {
        load(key: key) != nil
    }
}
