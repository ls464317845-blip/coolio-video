import Foundation
import CryptoKit
import LocalAuthentication

/// 加密核心：
/// - 主密钥(masterKey)：32 字节随机数，AES-256-GCM 用于加密视频文件。
/// - 主密钥存钥匙串并由面容 ID 保护（人脸解锁通道）。
/// - 密码解锁通道：用 HKDF-SHA256 从密码+salt 派生 KEK，AES-GCM 把主密钥封装后存 UserDefaults。
/// - 每个加密文件使用 AES.GCM 一次性随机数，combined 数据含 nonce+tag+ciphertext。
final class CryptoManager: ObservableObject {
    static let shared = CryptoManager()

    @Published private(set) var isConfigured = false
    @Published private(set) var isUnlocked = false

    private let saltKey = "vv.vault.salt"
    private let wrappedKeyKey = "vv.vault.wrappedKey"
    private let verifierKey = "vv.vault.verifier"

    private var masterKey: SymmetricKey?

    private init() {
        refresh()
    }

    func refresh() {
        let configured = UserDefaults.standard.data(forKey: wrappedKeyKey) != nil
        isConfigured = configured
        isUnlocked = masterKey != nil
    }

    // MARK: - 初始化 / 解锁

    /// 首次设置密码，生成主密钥并同时配置人脸与密码两种解锁通道。
    func configure(password: String) throws {
        let key = SymmetricKey(size: .bits256)
        let keyData = key.withUnsafeBytes { Data($0) }

        let salt = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        let kek = deriveKey(password: password, salt: salt)
        let wrapped = try AES.GCM.seal(keyData, using: kek).combined
        let verifier = try AES.GCM.seal(Data("VideoVault".utf8), using: key).combined

        UserDefaults.standard.set(salt, forKey: saltKey)
        UserDefaults.standard.set(wrapped, forKey: wrappedKeyKey)
        UserDefaults.standard.set(verifier, forKey: verifierKey)

        try KeychainManager.saveMasterKey(keyData, requireBiometry: true)
        masterKey = key
        refresh()
    }

    /// 密码解锁：派生 KEK -> 解封主密钥 -> 校验 verifier。
    func unlock(password: String) throws {
        guard let salt = UserDefaults.standard.data(forKey: saltKey),
              let wrapped = UserDefaults.standard.data(forKey: wrappedKeyKey),
              let verifier = UserDefaults.standard.data(forKey: verifierKey) else {
            throw VaultError.setupRequired
        }
        let kek = deriveKey(password: password, salt: salt)
        let box = try AES.GCM.SealedBox(combined: wrapped)
        let keyData = try AES.GCM.open(box, using: kek)
        let key = SymmetricKey(data: keyData)
        let vBox = try AES.GCM.SealedBox(combined: verifier)
        _ = try AES.GCM.open(vBox, using: key)
        masterKey = key
        refresh()
    }

    /// 面容解锁：钥匙串在访问时自动弹出 Face ID。
    func unlockWithBiometry() throws {
        let keyData = try KeychainManager.loadMasterKey()
        masterKey = SymmetricKey(data: keyData)
        refresh()
    }

    /// 使用指定上下文做面容解锁（可复用已验证的 LAContext）。
    func unlockWithBiometry(context: LAContext) throws {
        let keyData = try KeychainManager.loadMasterKey(context: context)
        masterKey = SymmetricKey(data: keyData)
        refresh()
    }

    func lock() {
        masterKey = nil
        refresh()
    }

    /// 修改密码：用旧密码验证后，重新封装同一主密钥。
    func changePassword(old: String, new: String) throws {
        try unlock(password: old)
        guard let key = masterKey,
              let salt = UserDefaults.standard.data(forKey: saltKey) else {
            throw VaultError.locked
        }
        let keyData = key.withUnsafeBytes { Data($0) }
        let newKek = deriveKey(password: new, salt: salt)
        let wrapped = try AES.GCM.seal(keyData, using: newKek).combined
        UserDefaults.standard.set(wrapped, forKey: wrappedKeyKey)
    }

    /// 校验当前密码是否正确（不解锁）。
    func verify(password: String) -> Bool {
        guard let salt = UserDefaults.standard.data(forKey: saltKey),
              let wrapped = UserDefaults.standard.data(forKey: wrappedKeyKey),
              let verifier = UserDefaults.standard.data(forKey: verifierKey) else { return false }
        do {
            let kek = deriveKey(password: password, salt: salt)
            let box = try AES.GCM.SealedBox(combined: wrapped)
            let keyData = try AES.GCM.open(box, using: kek)
            let key = SymmetricKey(data: keyData)
            let vBox = try AES.GCM.SealedBox(combined: verifier)
            _ = try AES.GCM.open(vBox, using: key)
            return true
        } catch { return false }
    }

    /// 完全重置加密文件夹（删除主密钥与所有包裹数据）。
    func resetVault() {
        KeychainManager.deleteMasterKey()
        UserDefaults.standard.removeObject(forKey: saltKey)
        UserDefaults.standard.removeObject(forKey: wrappedKeyKey)
        UserDefaults.standard.removeObject(forKey: verifierKey)
        masterKey = nil
        refresh()
    }

    // MARK: - 文件加解密

    func requireKey() throws -> SymmetricKey {
        guard let masterKey else { throw VaultError.locked }
        return masterKey
    }

    /// 加密明文为 combined 数据（nonce || tag || ciphertext）。
    func encrypt(_ plaintext: Data) throws -> Data {
        let key = try requireKey()
        guard let combined = try AES.GCM.seal(plaintext, using: key).combined else {
            throw VaultError.encryptionFailed
        }
        return combined
    }

    /// 解密 combined 数据。
    func decrypt(_ combined: Data) throws -> Data {
        let key = try requireKey()
        let box = try AES.GCM.SealedBox(combined: combined)
        return try AES.GCM.open(box, using: key)
    }

    // MARK: - 内部

    private func deriveKey(password: String, salt: Data) -> SymmetricKey {
        let key: SymmetricKey = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: Data(password.utf8)),
            salt: salt,
            info: Data("VideoVault-KEK-v1".utf8),
            outputByteCount: 32
        )
        return key
    }
}
