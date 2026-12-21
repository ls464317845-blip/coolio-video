import Foundation

/// 外观主题模式
enum ThemeMode: String, Codable, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }
}

/// 加密文件夹默认解锁方式
enum UnlockMethod: String, Codable, CaseIterable, Identifiable {
    case faceID
    case password

    var id: String { rawValue }

    var title: String {
        switch self {
        case .faceID: return "面容 ID"
        case .password: return "密码"
        }
    }
}

enum VaultError: LocalizedError {
    case setupRequired
    case locked
    case invalidPassword
    case decryptionFailed
    case encryptionFailed
    case keychainUnavailable
    case biometryUnavailable
    case fileNotFound
    case notFolder
    case moveFailed(String)

    var errorDescription: String? {
        switch self {
        case .setupRequired: return "尚未设置加密文件夹密码"
        case .locked: return "加密文件夹已锁定"
        case .invalidPassword: return "密码错误"
        case .decryptionFailed: return "解密失败，数据可能已损坏"
        case .encryptionFailed: return "加密失败"
        case .keychainUnavailable: return "钥匙串不可用"
        case .biometryUnavailable: return "此设备不支持面容 ID"
        case .fileNotFound: return "文件不存在"
        case .notFolder: return "只能选择文件夹，不能选择文件"
        case .moveFailed(let reason): return reason
        }
    }
}
