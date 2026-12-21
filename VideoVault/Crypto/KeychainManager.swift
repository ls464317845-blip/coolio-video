import Foundation
import Security
import LocalAuthentication

/// 把主密钥存进系统钥匙串，并用面容 ID 作为访问控制条件。
/// 只有用户通过 Face ID（含设备密码回退）验证后，SecItemCopyMatching 才会返回数据。
enum KeychainManager {
    private static let service = "com.videovault.masterkey"
    private static let account = "vault.master"

    private static func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    /// 保存主密钥，访问需要面容 ID / 设备密码。
    static func saveMasterKey(_ key: Data, requireBiometry: Bool) throws {
        var accessFlags: SecAccessControlCreateFlags = []
        if requireBiometry && LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) {
            accessFlags.insert(.biometryCurrentSet)
            accessFlags.insert(.or)
            accessFlags.insert(.devicePasscode)
        }
        let access = SecAccessControlCreateWithFlags(
            nil,
            kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            accessFlags,
            nil
        )

        var query = baseQuery()
        query[kSecValueData as String] = key
        query[kSecAttrLabel as String] = "VideoVault 加密主密钥"
        if let access { query[kSecAttrAccessControl as String] = access }

        // 先删除旧项，保证幂等
        SecItemDelete(baseQuery() as CFDictionary)
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw VaultError.keychainUnavailable
        }
    }

    /// 面容 ID 验证后读取主密钥。context 可传入自定义 LAContext 以复用验证。
    static func loadMasterKey(context: LAContext? = nil) throws -> Data {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        if let context {
            query[kSecUseAuthenticationContext as String] = context
            query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIAllow
        }
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else {
            throw VaultError.locked
        }
        return data
    }

    static func hasMasterKey() -> Bool {
        var query = baseQuery()
        query[kSecReturnData as String] = false
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        return status == errSecSuccess
    }

    static func deleteMasterKey() {
        SecItemDelete(baseQuery() as CFDictionary)
    }
}
