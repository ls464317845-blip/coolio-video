import Foundation
import AVFoundation
import SwiftUI

/// 管理三类文件夹：
/// - App 自带文件夹：Documents/Videos/（打开 App 即创建，可用「文件」App 拖入）
/// - 用户授权文件夹：通过安全作用域 bookmark 持久化，重启后仍可访问
/// - 私密文件夹：Documents/Vault/（AES-GCM 加密，.vvenc）
final class VideoLibrary: ObservableObject {
    static let shared = VideoLibrary()

    @Published var plainVideos: [VideoItem] = []          // 普通视频（自带 + 授权）
    @Published var vaultVideos: [VideoItem] = []
    @Published var authorizedFolders: [AuthorizedFolder] = []
    @Published var errorMessage: String?

    private let fm = FileManager.default
    private let crypto = CryptoManager.shared
    private let bookmarksKey = "vv.authorizedFolders"

    private var documentsURL: URL {
        fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    var videosURL: URL { documentsURL.appendingPathComponent("Videos", isDirectory: true) }
    var vaultURL: URL { documentsURL.appendingPathComponent("Vault", isDirectory: true) }

    private let videoExts = ["mp4", "mov", "m4v", "avi", "mkv", "wmv", "flv", "webm"]

    /// 已解析并处于安全作用域访问中的授权文件夹 URL
    private var resolvedFolderURLs: [UUID: URL] = [:]

    private init() {
        prepareFolders()
        restoreAuthorizedFolders()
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

    /// 打开 App 时重新扫描（入口处调用，确保移入的新视频被看到）
    func prepareAndScan() {
        prepareFolders()
        refresh()
    }

    func documentsDirectoryDescription() -> String { documentsURL.path }

    // MARK: - 授权文件夹（安全作用域 bookmark）

    /// 选择文件夹后调用，保存 bookmark 并持久化，重启后仍可用。
    func authorizeFolder(_ url: URL) {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try url.bookmarkData(
                options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            if !authorizedFolders.contains(where: { $0.name == url.lastPathComponent }) {
                let folder = AuthorizedFolder(id: UUID(), name: url.lastPathComponent, bookmarkData: data)
                authorizedFolders.append(folder)
                persistBookmarks()
            }
            refresh()
        } catch {
            errorMessage = "授权文件夹失败：\(error.localizedDescription)"
        }
    }

    func removeAuthorizedFolder(_ folder: AuthorizedFolder) {
        authorizedFolders.removeAll { $0.id == folder.id }
        resolvedFolderURLs[folder.id]?.stopAccessingSecurityScopedResource()
        resolvedFolderURLs[folder.id] = nil
        persistBookmarks()
        refresh()
    }

    private func persistBookmarks() {
        guard let data = try? JSONEncoder().encode(authorizedFolders) else { return }
        UserDefaults.standard.set(data, forKey: bookmarksKey)
    }

    private func restoreAuthorizedFolders() {
        guard let data = UserDefaults.standard.data(forKey: bookmarksKey),
              let folders = try? JSONDecoder().decode([AuthorizedFolder].self, from: data) else { return }
        authorizedFolders = folders
        for folder in folders {
            var stale = false
            if let url = try? URL(
                resolvingBookmarkData: folder.bookmarkData,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            ) {
                if url.startAccessingSecurityScopedResource() {
                    resolvedFolderURLs[folder.id] = url
                }
            }
        }
    }

    // MARK: - 扫描

    /// 刷新所有文件夹的视频列表（自带 + 授权 + 私密）
    func refresh() {
        var plain: [VideoItem] = scan(folder: videosURL, encrypted: false, source: .own, folderName: "视频")
        for folder in authorizedFolders {
            guard let root = resolvedFolderURLs[folder.id] else { continue }
            plain.append(contentsOf: scan(folder: root, encrypted: false, source: .authorized(folder.id), folderName: folder.name))
        }
        plainVideos = plain.sorted { $0.createdAt > $1.createdAt }
        vaultVideos = scan(folder: vaultURL, encrypted: true, source: .vault, folderName: "私密")
            .sorted { $0.createdAt > $1.createdAt }
    }

    private func scan(folder: URL, encrypted: Bool, source: VideoSource, folderName: String) -> [VideoItem] {
        guard let files = try? fm.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.fileSizeKey, .creationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        return files.compactMap { url in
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
                isEncrypted: encrypted,
                folderName: folderName,
                source: source
            )
        }
    }

    /// MX Player 风格的文件夹分组
    func groupedVideos(_ items: [VideoItem]) -> [VideoGroup] {
        var groups: [String: VideoGroup] = [:]
        for item in items {
            let key: String
            switch item.source {
            case .own: key = "own"
            case .authorized(let id): key = "auth-\(id.uuidString)"
            case .vault: key = "vault"
            }
            if groups[key] == nil {
                groups[key] = VideoGroup(id: key, name: item.folderName, source: item.source, items: [])
            }
            groups[key]?.items.append(item)
        }
        return groups.values.sorted { $0.name < $1.name }
    }

    private func decryptedName(for fileName: String, encrypted: Bool) -> String {
        guard encrypted else { return fileName }
        return fileName.replacingOccurrences(of: ".vvenc", with: "")
    }

    // MARK: - 导入 / 移入

    func importVideos(from urls: [URL], toVault: Bool) async {
        for url in urls {
            let didAccess = url.startAccessingSecurityScopedResource()
            defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                let originalName = url.lastPathComponent
                let name = toVault ? originalName + ".vvenc" : originalName
                let target = (toVault ? vaultURL : videosURL).appendingPathComponent(uniqueName(name))
                let output = toVault ? try crypto.encrypt(data) : data
                try output.write(to: target, options: .atomic)
            } catch {
                await MainActor.run { self.errorMessage = "导入失败：\(error.localizedDescription)" }
            }
        }
        await MainActor.run { self.refresh() }
    }

    /// 把普通视频（自带或授权文件夹）移入私密文件夹。授权文件夹的源文件保留（只复制）。
    func moveToVault(_ item: VideoItem) throws {
        guard !item.isEncrypted else { return }
        guard let src = sourceURL(for: item) else { throw VaultError.fileNotFound }
        let data = try Data(contentsOf: src)
        let enc = try crypto.encrypt(data)
        let target = vaultURL.appendingPathComponent(uniqueName(item.name + ".vvenc"))
        try enc.write(to: target, options: .atomic)
        // 自带文件夹是"移入"，删除源文件；授权文件夹只读，保留
        if case .own = item.source { try? fm.removeItem(at: src) }
        refresh()
    }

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
        // 授权文件夹为只读，不删除源文件
        guard case .authorized = item.source else {
            if let url = sourceURL(for: item) { try? fm.removeItem(at: url) }
            refresh()
            return
        }
        refresh()
    }

    func deleteAll(inVault: Bool) {
        let folder = inVault ? vaultURL : videosURL
        guard let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
        for url in files { try? fm.removeItem(at: url) }
        refresh()
    }

    // MARK: - 播放用临时文件

    func sourceURL(for item: VideoItem) -> URL? {
        switch item.source {
        case .own:
            return videosURL.appendingPathComponent(item.relativePath)
        case .authorized(let id):
            return resolvedFolderURLs[id]?.appendingPathComponent(item.relativePath)
        case .vault:
            return vaultURL.appendingPathComponent(item.relativePath)
        }
    }

    func temporaryPlaybackURL(for item: VideoItem) throws -> URL {
        guard let src = sourceURL(for: item) else { throw VaultError.fileNotFound }
        let didAccess = src.startAccessingSecurityScopedResource()
        defer { if didAccess { src.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: src)
        let output = item.isEncrypted ? try crypto.decrypt(data) : data

        let ext = (item.name as NSString).pathExtension.lowercased()
        let tmpName = "VideoVault-" + UUID().uuidString + (ext.isEmpty ? ".mp4" : "." + ext)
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
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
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
