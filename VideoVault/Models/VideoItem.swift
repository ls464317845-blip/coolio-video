import Foundation

/// 视频来源：App 自带文件夹 / 用户授权的外部文件夹 / 私密（加密）文件夹
enum VideoSource: Codable, Hashable {
    case own
    case authorized(UUID)
    case vault
}

/// 一条视频记录。
/// `id` 由「来源 + 相对路径」生成，刷新、重启后保持不变：
/// 列表 diff 不会闪烁，播放进度 / 画面设置也能按视频稳定记忆。
struct VideoItem: Identifiable, Hashable, Codable {
    let id: String
    let name: String
    let relativePath: String      // 相对其来源文件夹根目录的路径（可含子目录）
    let size: Int64
    let createdAt: Date
    let isEncrypted: Bool
    let folderName: String        // 所在子文件夹名，用于分组显示
    let source: VideoSource

    var displayName: String { name }

    static func stableID(source: VideoSource, relativePath: String) -> String {
        switch source {
        case .own:
            return "own|" + relativePath
        case .authorized(let folderID):
            return "auth|\(folderID.uuidString)|" + relativePath
        case .vault:
            return "vault|" + relativePath
        }
    }

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }
}

/// 一个文件夹分组（MX Player 风格：文件夹 -> 视频列表）
struct VideoGroup: Identifiable, Hashable {
    let id: String
    let name: String
    let source: VideoSource
    var items: [VideoItem]
}

/// 用户授权的文件夹（安全作用域 bookmark 持久化）
struct AuthorizedFolder: Identifiable, Hashable, Codable {
    let id: UUID
    let name: String
    let bookmarkData: Data
}
