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

/// 视频解码器偏好。iOS 主流方案是 AVFoundation + VideoToolbox 硬件解码，
/// 这里不引入 FFmpeg/VLC 等第三方库，只通过 AVURLAsset 的加载策略表达偏好。
enum DecoderMode: String, Codable, CaseIterable, Identifiable {
    case auto
    case hardware
    case software

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return "自动（推荐）"
        case .hardware: return "硬件解码"
        case .software: return "兼容解码"
        }
    }

    var shortTitle: String {
        switch self {
        case .auto: return "自动"
        case .hardware: return "硬解"
        case .software: return "软解"
        }
    }

    var detail: String {
        switch self {
        case .auto: return "系统自动选择硬件或软件解码"
        case .hardware: return "优先 VideoToolbox 硬件解码，功耗更低"
        case .software: return "精确加载模式，兼容性优先、功耗更高"
        }
    }
}
