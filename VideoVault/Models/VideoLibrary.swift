import Foundation
import AVFoundation
import SwiftUI

/// 管理 App 自带文件夹（Documents，可在「文件」App 中访问，开启共享）与加密文件夹。
/// - 普通视频：Documents/Videos/
/// - 加密视频：Documents/Vault/（内容为 AES-GCM combined 数据，扩展名 .vvenc）
final class VideoLibrary: ObservableObject {
    static let shared = VideoLibrary()

    @Published var plainVideos: [VideoItem] = []
    @Published var vaultVideos: [VideoItem] = []
    @Published var errorMessage: String?

    private let fm = FileManager.default
    private let crypto = CryptoManager.shared

    private var documentsURL: URL {
        fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    var videosURL: URL { documentsURL.appendingPathComponent("Videos", isDirectory: true) }
    var vaultURL: URL { documentsURL.appendingPathComponent("Vault", isDirectory: true) }

    private let videoExts = ["mp4", "mov", "m4v", "avi", "mkv", "wmv", "flv", "webm"]

    private init() {
        prepareFolders()
        refresh()
    }

    // MARK: - 文件夹

    private func prepareFolders() {
        for url in [videosURL, vaultURL] {
            if !fm.fileExists(atPath: url.path) {
                try? fm.createDirectory(at: url, withIntermediateDirectories: true)
            }
        }
    }

    /// 让「文件」App 可见 App 自带文件夹。
    func documentsDirectoryDescription() -> String {
        documentsURL.path
    }

    // MARK: - 扫描

    func refresh() {
        plainVideos = scan(folder: videosURL, encrypted: false)
        vaultVideos = scan(folder: vaultURL, encrypted: true)
    }

    private func scan(folder: URL, encrypted: Bool) -> [VideoItem] {
        guard let files = try? fm.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.fileSizeKey, .creationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        let items: [VideoItem] = files.compactMap { url in
            let ext = url.pathExtension.lowercased()
            let isEnc = ext == "vvenc"
            if encrypted {
                guard isEnc else { return nil }
            } else {
                guard videoExts.contains(ext) else { return nil }
            }
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .creationDateKey])
            return VideoItem(
                id: UUID(),
                name: decryptedName(for: url.lastPathComponent, encrypted: encrypted),
                relativePath: url.lastPathComponent,
                size: Int64(values?.fileSize ?? 0),
                createdAt: values?.creationDate ?? Date(),
                isEncrypted: encrypted
            )
        }
        return items.sorted { $0.createdAt > $1.createdAt }
    }

    private func decryptedName(for fileName: String, encrypted: Bool) -> String {
        guard encrypted else { return fileName }
        return fileName.replacingOccurrences(of: ".vvenc", with: "")
    }

    // MARK: - 导入 / 移入

    /// 从外部 URL（文件 App / 相册导出）复制视频到指定文件夹（不删除源文件）。
    func importVideos(from urls: [URL], toVault: Bool) async {
        for url in urls {
            let didAccess = url.startAccessingSecurityScopedResource()
            defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                let originalName = url.lastPathComponent
                let name = toVault ? originalName + ".vvenc" : originalName
                let target = (toVault ? vaultURL : videosURL)
                    .appendingPathComponent(uniqueName(name))
                let output = toVault ? try crypto.encrypt(data) : data
                try output.write(to: target, options: .atomic)
            } catch {
                await MainActor.run { self.errorMessage = "导入失败：\(error.localizedDescription)" }
            }
        }
        await MainActor.run { self.refresh() }
    }

    /// 把普通视频移入加密文件夹（加密后删除原文件）。
    func moveToVault(_ item: VideoItem) throws {
        guard !item.isEncrypted else { return }
        let src = videosURL.appendingPathComponent(item.relativePath)
        let data = try Data(contentsOf: src)
        let enc = try crypto.encrypt(data)
        let target = vaultURL.appendingPathComponent(uniqueName(item.name + ".vvenc"))
        try enc.write(to: target, options: .atomic)
        try? fm.removeItem(at: src)
        refresh()
    }

    /// 把加密视频移出到普通文件夹（解密后删除加密文件）。
    func moveToPlain(_ item: VideoItem) throws {
        guard item.isEncrypted else { return }
        let src = vaultURL.appendingPathComponent(item.relativePath)
        let enc = try Data(contentsOf: src)
        let plain = try crypto.decrypt(enc)
        let name = decryptedName(for: item.relativePath, encrypted: true)
        let target = videosURL.appendingPathComponent(uniqueName(name))
        try plain.write(to: target, options: .atomic)
        try? fm.removeItem(at: src)
        refresh()
    }

    // MARK: - 删除

    func delete(_ item: VideoItem) {
        let folder = item.isEncrypted ? vaultURL : videosURL
        let url = folder.appendingPathComponent(item.relativePath)
        try? fm.removeItem(at: url)
        refresh()
    }

    func deleteAll(inVault: Bool) {
        let folder = inVault ? vaultURL : videosURL
        guard let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
        for url in files { try? fm.removeItem(at: url) }
        refresh()
    }

    // MARK: - 播放用临时文件

    /// 将视频解密/复制到临时目录，返回一个可被 AVPlayer 直接播放的 URL。
    func temporaryPlaybackURL(for item: VideoItem) throws -> URL {
        let folder = item.isEncrypted ? vaultURL : videosURL
        let src = folder.appendingPathComponent(item.relativePath)
        let data = try Data(contentsOf: src)
        let output = item.isEncrypted ? try crypto.decrypt(data) : data

        let ext = (item.name as NSString).pathExtension.lowercased()
        let tmpName = UUID().uuidString + (ext.isEmpty ? ".mp4" : "." + ext)
        let tmp = fm.temporaryDirectory.appendingPathComponent(tmpName)
        try output.write(to: tmp, options: .atomic)
        return tmp
    }

    func clearTemporaryFiles() {
        guard let files = try? fm.contentsOfDirectory(at: fm.temporaryDirectory, includingPropertiesForKeys: nil) else { return }
        for url in files where url.lastPathComponent.hasPrefix("VideoVault-") {
            try? fm.removeItem(at: url)
        }
    }

    // MARK: - 工具

    private func uniqueName(_ name: String) -> String {
        let folderSeed = name
        let base = (folderSeed as NSString).deletingPathExtension
        let ext = (folderSeed as NSString).pathExtension
        var candidate = name
        var index = 1
        while fm.fileExists(atPath: videosURL.appendingPathComponent(candidate).path) ||
              fm.fileExists(atPath: vaultURL.appendingPathComponent(candidate).path) {
            candidate = ext.isEmpty ? "\(base) (\(index))" : "\(base) (\(index)).\(ext)"
            index += 1
        }
        return candidate
    }
}
