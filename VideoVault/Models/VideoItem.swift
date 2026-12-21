import Foundation

/// 视频来源：App 自带文件夹 / 用户授权的外部文件夹 / 私密（加密）文件夹
enum VideoSource: Codable, Hashable {
    case own
    case authorized(UUID)
    case vault

    /// 稳定字符串标识，用于列表项 ID / 持久化。
    var key: String {
        switch self {
        case .own: return "own"
        case .authorized(let id): return "auth-\(id.uuidString)"
        case .vault: return "vault"
        }
    }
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
    let folderName: String        // 所在子文件夹相对路径，兼容旧数据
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

    /// 所在目录（相对来源根目录，根目录为空字符串）。
    var directoryPath: String {
        let dir = (relativePath as NSString).deletingLastPathComponent
        return dir == "." ? "" : dir
    }

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }
}

/// 一个文件夹分组（兼容旧接口）
struct VideoGroup: Identifiable, Hashable {
    let id: String
    let name: String
    let source: VideoSource
    var items: [VideoItem]
}

/// 文件夹列表 / 文件夹页里的一个文件夹节点。
/// 列表平铺所有「直接含视频」的目录：`name` 只显示文件夹自己的名字（如 download、文件夹1），
/// `videoCount` / `totalSize` 仅统计该目录下的直属视频，与点进去看到的列表一致。
struct MediaFolder: Identifiable, Hashable {
    let id: String
    let name: String
    let path: String            // 相对于来源根目录的路径，根目录为 ""
    let source: VideoSource
    let videoCount: Int         // 该文件夹直属视频数量（不含子文件夹）
    let totalSize: Int64
    let latestDate: Date

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: totalSize, countStyle: .file)
    }

    /// 上级目录相对路径（根目录下的文件夹为空字符串），用于提示子文件夹来源。
    var parentPath: String {
        let parent = (path as NSString).deletingLastPathComponent
        return parent == "." ? "" : parent
    }
}

/// 递归浏览的导航路由：来源 + 当前相对目录路径 + 标题。
struct FolderRoute: Hashable {
    let source: VideoSource
    let path: String
    let title: String
}

/// 文件列表排序字段
enum MediaSortField: String, CaseIterable, Identifiable {
    case name
    case date
    case size

    var id: String { rawValue }

    var title: String {
        switch self {
        case .name: return "名称"
        case .date: return "日期"
        case .size: return "大小"
        }
    }

    var icon: String {
        switch self {
        case .name: return "textformat.abc"
        case .date: return "calendar"
        case .size: return "internaldrive"
        }
    }
}

/// 用户授权的文件夹（安全作用域 bookmark 持久化）
struct AuthorizedFolder: Identifiable, Hashable, Codable {
    let id: UUID
    let name: String
    let bookmarkData: Data
}

/// 私密视频移入前的原始位置，用于移出时准确还原（含子目录与授权文件夹）。
struct VaultOrigin: Codable, Hashable {
    let source: VideoSource
    let relativePath: String   // 相对来源根目录（含子目录）
    let name: String
}
