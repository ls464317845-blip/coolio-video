import Foundation

/// 一条视频记录。加密文件夹内的视频以 .vvenc 后缀存储，普通视频为原始文件。
struct VideoItem: Identifiable, Hashable, Codable {
    let id: UUID
    let name: String
    let relativePath: String      // 相对文件夹根目录的路径
    let size: Int64
    let createdAt: Date
    let isEncrypted: Bool

    var displayName: String { name }
}

extension VideoItem {
    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }
}
