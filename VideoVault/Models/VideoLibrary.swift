import Foundation
import AVFoundation
import SwiftUI

/// 管理三类文件夹：
/// - App 自带文件夹：<Documents>/XSPlayer/Videos/（打开 App 即创建，可在「文件」App 中移入视频）
/// - 用户授权文件夹：通过 UIDocumentPicker 选择并持久化 bookmark，重启后仍可访问
/// - 私密文件夹：<Documents>/XSPlayer/Private/（AES-GCM 加密，.vvenc）
final class VideoLibrary: ObservableObject {
    static let shared = VideoLibrary()

    @Published var plainVideos: [VideoItem] = []
    @Published var vaultVideos: [VideoItem] = []
    @Published var authorizedFolders: [AuthorizedFolder] = []
    @Published var errorMessage: String?

    private let fm = FileManager.default
    private let crypto = CryptoManager.shared
    private let bookmarksKey = "vv.authorizedFolders"

    /// App 自带根目录名（对应「下载/XSPlayer」的语义，见 README 说明）
    static let rootFolderName = "XSPlayer"

    private var documentsURL: URL {
        fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    /// 媒体根目录：<Documents>/XSPlayer
    var rootURL: URL { documentsURL.appendingPathComponent(Self.rootFolderName, isDirectory: true) }
    var videosURL: URL { rootURL.appendingPathComponent("Videos", isDirectory: true) }
    var vaultURL: URL { rootURL.appendingPathComponent("Private", isDirectory: true) }

    private let videoExts = ["mp4", "mov", "m4v", "avi", "mkv", "wmv", "flv", "webm"]

    /// 已解析并处于访问状态的授权文件夹 URL
    private var resolvedFolderURLs: [UUID: URL] = [:]

    private init() {
        prepareFolders()
        restoreAuthorizedFolders()
        refresh()
    }

    // MARK: - 文件夹

    private func prepareFolders() {
        for url in [rootURL, videosURL, vaultURL] {
            if !fm.fileExists(atPath: url.path) {
                try? fm.createDirectory(at: url, withIntermediateDirectories: true)
            }
        }
    }

    func prepareAndScan() {
        prepareFolders()
        refresh()
    }

    func documentsDirectoryDescription() -> String { rootURL.path }

    // MARK: - 授权文件夹（bookmark 持久化）

    /// 由 FolderPicker 选中文件夹后调用：保存 bookmark、立即解析访问、刷新。
    func authorizeFolder(_ url: URL) {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try url.bookmarkData(
                options: [.minimalBookmark],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            let id = UUID()
            if !authorizedFolders.contains(where: { $0.name == url.lastPathComponent }) {
                let folder = AuthorizedFolder(id: id, name: url.lastPathComponent, bookmarkData: data)
                authorizedFolders.append(folder)
                persistBookmarks()
            }
            // 关键：立即把选中的文件夹加入解析表，否则刷新时会被跳过
            url.startAccessingSecurityScopedResource()
            resolvedFolderURLs[id] = url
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
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            ) {
                if url.startAccessingSecurityScopedResource() {
                    resolvedFolderURLs[folder.id] = url
                }
            }
        }
    }

    // MARK: - 扫描（递归）

    func refresh() {
        var plain: [VideoItem] = scan(folder: videosURL, encrypted: false, source: .own, folderName: "我的视频")
        for folder in authorizedFolders {
            guard let root = resolvedFolderURLs[folder.id] else { continue }
            plain.append(contentsOf: scan(folder: root, encrypted: false, source: .authorized(folder.id), folderName: folder.name))
        }
        plainVideos = plain.sorted { $0.createdAt > $1.createdAt }
        vaultVideos = scan(folder: vaultURL, encrypted: true, source: .vault, folderName: "私密")
            .sorted { $0.createdAt > $1.createdAt }
    }

    /// 递归扫描文件夹（含子目录），视频相对路径保留子目录结构。
    private func scan(folder: URL, encrypted: Bool, source: VideoSource, folderName: String) -> [VideoItem] {
        guard let enumerator = fm.enumerator(
            at: folder,
            includingPropertiesForKeys: [.fileSizeKey, .creationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var items: [VideoItem] = []
        for case let url as URL in enumerator {
            let ext = url.pathExtension.lowercased()
            let isEnc = ext == "vvenc"
            if encrypted {
                guard isEnc else { continue }
            } else {
                guard videoExts.contains(ext) else { continue }
            }
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .creationDateKey])
            let relative = relativePath(of: url, under: folder)
            let subFolder = (relative as NSString).deletingLastPathComponent
            let groupName = subFolder.isEmpty || subFolder == "." ? folderName : subFolder
            items.append(VideoItem(
                id: UUID(),
                name: decryptedName(for: url.lastPathComponent, encrypted: encrypted),
                relativePath: relative,
                size: Int64(values?.fileSize ?? 0),
                createdAt: values?.creationDate ?? Date(),
                isEncrypted: encrypted,
                folderName: groupName,
                source: source
            ))
        }
        return items
    }

    private func relativePath(of url: URL, under root: URL) -> String {
        let path = url.path
        let rootPath = root.path
        if path.hasPrefix(rootPath) {
            return String(path.dropFirst(rootPath.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        return url.lastPathComponent
    }

    /// 选集：与给定视频同文件夹下的其它视频
    func episodes(for item: VideoItem) -> [VideoItem] {
        let pool: [VideoItem]
        switch item.source {
        case .vault: pool = vaultVideos
        case .own: pool = plainVideos.filter { if case .own = $0.source { return true } else { return false } }
        case .authorized(let id):
            pool = plainVideos.filter { if case .authorized(let a) = $0.source { return a == id } else { return false } }
        }
        // 同一相对子目录
        let dir = (item.relativePath as NSString).deletingLastPathComponent
        let sameDir = pool.filter { (($0.relativePath as NSString).deletingLastPathComponent) == dir }
        return sameDir.isEmpty ? pool : sameDir
    }

    /// MX Player 风格分组
    func groupedVideos(_ items: [VideoItem]) -> [VideoGroup] {
        var groups: [String: VideoGroup] = [:]
        for item in items {
            let key: String
            switch item.source {
            case .own: key = "own|\(item.folderName)"
            case .authorized(let id): key = "auth-\(id.uuidString)|\(item.folderName)"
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

    func moveToVault(_ item: VideoItem) throws {
        guard !item.isEncrypted else { return }
        guard let src = sourceURL(for: item) else { throw VaultError.fileNotFound }
        let data = try Data(contentsOf: src)
        let enc = try crypto.encrypt(data)
        let target = vaultURL.appendingPathComponent(uniqueName(item.name + ".vvenc"))
        try enc.write(to: target, options: .atomic)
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
        if case .authorized = item.source { refresh(); return }
        if let url = sourceURL(for: item) { try? fm.removeItem(at: url) }
        refresh()
    }

    func deleteAll(inVault: Bool) {
        let folder = inVault ? vaultURL : videosURL
        guard let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
        for url in files { try? fm.removeItem(at: url) }
        refresh()
    }

    // MARK: - 播放

    func sourceURL(for item: VideoItem) -> URL? {
        switch item.source {
        case .own: return videosURL.appendingPathComponent(item.relativePath)
        case .authorized(let id): return resolvedFolderURLs[id]?.appendingPathComponent(item.relativePath)
        case .vault: return vaultURL.appendingPathComponent(item.relativePath)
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
