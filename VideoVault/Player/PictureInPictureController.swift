import Foundation

/// 兼容层：画中画实现已迁移到 PiPManager（单例），此处仅保留文件名以兼容历史引用。
/// 具体逻辑见 PiPManager.swift。
enum PictureInPictureCompat {
    static var manager: PiPManager { PiPManager.shared }
}
