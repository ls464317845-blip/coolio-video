import Foundation
import AVFoundation
import SwiftUI

/// 管理三类文件夹：
/// - App 自带文件夹：<Documents>/XSPlayer/Videos/（打开 App 即创建，可在「文件」App 中移入视频）
/// - 用户授权文件夹：通过文件夹选择器授权并持久化 bookmark，重启后仍可访问
/// - 私密文件夹：<Documents>/XSPlayer/Private/（AES-GCM 加密，.vvenc）
///
/// 刷新策略（无感刷新）：
/// - 扫描放在后台队列执行，主线程只做「差异更新」，内容没变就不发布；
/// - 每条视频的 id 由来源 + 相对路径稳定生成，列表行身份不变，不闪烁、不重置滚动位置。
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
    private static let videoExts: Set<String> = ["mp4", "mov", "m4v", "avi", "mkv", "wmv", "flv", "webm"]

    private var documentsURL: URL {
        fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    /// 媒体根目录：<Documents>/XSPlayer
    var rootURL: URL { documentsURL.appendingPathComponent(Self.rootFolderName, isDirectory: true) }
    var videosURL: URL { rootURL.appendingPathComponent("Videos", isDirectory: true) }
    var vaultURL: URL { rootURL.appendingPathComponent("Private", isDirectory: true) }

    /// 已解析并处于访问状态的授权文件夹 URL（主线程读写）
    private var resolvedFolderURLs: [UUID: URL] = [:]

    // 后台扫描状态（仅在主线程访问）
    private let scanQueue = DispatchQueue(label: "com.coolio.player.library.scan", qos: .userInitiated)
    private var isScanning = false
    private var needsRescan = false

    private init() {
        prepareFolders()
        restoreAuthorizedFolders()
        refresh()
    }

    // MARK: - 文件夹

    private func prepareFolders() {
        for url in [rootURL, videosURL, vaultURL] where !fm.fileExists(atPath: url.path) {
            try? fm.createDirectory(at: url, withIntermediateDirectories: true)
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
        do {
            let data = try url.bookmarkData(
                options: [.minimalBookmark],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            let name = url.lastPathComponent
            if let index = authorizedFolders.firstIndex(where: { $0.name == name }) {
                let old = authorizedFolders[index]
                if resolvedFolderURLs[old.id] != url {
                    resolvedFolderURLs[old.id]?.stopAccessingSecurityScopedResource()
                }
                authorizedFolders[index] = AuthorizedFolder(id: old.id, name: name, bookmarkData: data)
                resolvedFolderURLs[old.id] = url
            } else {
                let folder = AuthorizedFolder(id: UUID(), name: name, bookmarkData: data)
                authorizedFolders.append(folder)
                resolvedFolderURLs[folder.id] = url
            }
            _ = didAccess
            persistBookmarks()
            refresh()
        } catch {
            if didAccess { url.stopAccessingSecurityScopedResource() }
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
            guard let url = try? URL(
                resolvingBookmarkData: folder.bookmarkData,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            ) else { continue }
            _ = url.startAccessingSecurityScopedResource()
            resolvedFolderURLs[folder.id] = url
            if stale,
               let fresh = try? url.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil),
               let index = authorizedFolders.firstIndex(where: { $0.id == folder.id }) {
                authorizedFolders[index] = AuthorizedFolder(id: folder.id, name: folder.name, bookmarkData: fresh)
                persistBookmarks()
            }
        }
    }

    /// 若某个授权文件夹尚未解析（例如系统回收了作用域），尝试重新解析并获取访问权。
    private func ensureAuthorizedAccess() {
        for folder in authorizedFolders where resolvedFolderURLs[folder.id] == nil {
            var stale = false
            guard let url = try? URL(
                resolvingBookmarkData: folder.bookmarkData,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            ) else { continue }
            _ = url.startAccessingSecurityScopedResource()
            resolvedFolderURLs[folder.id] = url
        }
    }

    // MARK: - 无感刷新

    /// 静默刷新：可在任意线程调用；后台扫描 + 主线程差异发布，不阻塞 UI、不闪烁。
    func refresh() {
        if Thread.isMainThread {
            startScanIfIdle()
        } else {
            DispatchQueue.main.async { [weak self] in self?.startScanIfIdle() }
        }
    }

    private func startScanIfIdle() {
        if isScanning {
            needsRescan = true
            return
        }
        isScanning = true
        ensureAuthorizedAccess()

        let folders = authorizedFolders
        let resolved = resolvedFolderURLs
        let videosURL = self.videosURL
        let vaultURL = self.vaultURL

        scanQueue.async { [weak self] in
            let plain = Self.scanPlain(videosURL: videosURL, folders: folders, resolved: resolved)
            let vault = Self.scanVault(vaultURL: vaultURL)
            DispatchQueue.main.async {
                guard let self else { return }
                if self.plainVideos != plain {
                    self.plainVideos = plain
                }
                if self.vaultVideos != vault {
                    self.vaultVideos = vault
                }
                self.isScanning = false
                if self.needsRescan {
                    self.needsRescan = false
                    self.startScanIfIdle()
                }
            }
        }
    }

    private static func scanPlain(videosURL: URL, folders: [AuthorizedFolder], resolved: [UUID: URL]) -> [VideoItem] {
        var items = scanFolder(videosURL, encrypted: false, source: .own, folderName: "我的视频")
        for folder in folders {
            guard let root = resolved[folder.id] else { continue }
            items.append(contentsOf: scanFolder(root, encrypted: false, source: .authorized(folder.id), folderName: folder.name))
        }
        return items.sorted(by: itemOrder)
    }

    private static func scanVault(vaultURL: URL) -> [VideoItem] {
        scanFolder(vaultURL, encrypted: true, source: .vault, folderName: "私密").sorted(by: itemOrder)
    }

    private static func itemOrder(_ a: VideoItem, _ b: VideoItem) -> Bool {
        if a.folderName != b.folderName {
            return a.folderName.localizedStandardCompare(b.folderName) == .orderedAscending
        }
        return a.name.localizedStandardCompare(b.name) == .orderedAscending
    }

    /// 递归扫描文件夹（含子目录），保留相对路径；可安全地在后台线程调用。
    private static func scanFolder(_ folder: URL, encrypted: Bool, source: VideoSource, folderName: String) -> [VideoItem] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: folder,
            includingPropertiesForKeys: [.fileSizeKey, .creationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }

        let rootPath = folder.standardizedFileURL.path
        var items: [VideoItem] = []

        for case let url as URL in enumerator {
            let ext = url.pathExtension.lowercased()
            if encrypted {
                guard ext == "vvenc" else { continue }
            } else {
                guard videoExts.contains(ext) else { continue }
            }
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .creationDateKey, .isRegularFileKey])
            if values?.isRegularFile == false { continue }

            let fullPath = url.standardizedFileURL.path
            var relative = url.lastPathComponent
            if fullPath.hasPrefix(rootPath) {
                relative = String(fullPath.dropFirst(rootPath.count))
                    .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            }
            guard !relative.isEmpty else { continue }

            let parent = (relative as NSString).deletingLastPathComponent
            let groupName = parent.isEmpty || parent == "." ? folderName : parent
            let rawName = url.lastPathComponent
            let name: String
            if encrypted {
                name = rawName.hasSuffix(".vvenc") ? String(rawName.dropLast(6)) : rawName
            } else {
                name = rawName
            }

            items.append(VideoItem(
                id: VideoItem.stableID(source: source, relativePath: relative),
                name: name,
                relativePath: relative,
                size: Int64(values?.fileSize ?? 0),
                createdAt: values?.creationDate ?? Date(timeIntervalSince1970: 0),
                isEncrypted: encrypted,
                folderName: groupName,
                source: source
            ))
        }
        return items
    }

    // MARK: - 选集 / 分组

    /// 选集：与给定视频同文件夹下的其它视频
    func episodes(for item: VideoItem) -> [VideoItem] {
        let pool: [VideoItem]
        switch item.source {
        case .vault:
            pool = vaultVideos
        case .own:
            pool = plainVideos.filter { if case .own = $0.source { return true } else { return false } }
        case .authorized(let id):
            pool = plainVideos.filter {
                if case .authorized(let a) = $0.source { return a == id } else { return false }
            }
        }
        let dir = (item.relativePath as NSString).deletingLastPathComponent
        let sameDir = pool.filter { (($0.relativePath as NSString).deletingLastPathComponent) == dir }
        return sameDir.isEmpty ? pool : sameDir
    }

    /// MX Player 风格分组：文件夹 -> 视频
    func groupedVideos(_ items: [VideoItem]) -> [VideoGroup] {
        var groups: [String: VideoGroup] = [:]
        for item in items {
            let key: String
            switch item.source {
            case .own: key = "own|\(item.folderName)"
            case .authorized(let id): key = "auth-\(id.uuidString)|\(item.folderName)"
            case .vault: key = "vault|\(item.folderName)"
            }
            if groups[key] == nil {
                groups[key] = VideoGroup(id: key, name: item.folderName, source: item.source, items: [])
            }
            groups[key]?.items.append(item)
        }
        return groups.values.sorted {
            if $0.name != $1.name {
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            return $0.id < $1.id
        }
    }

    // MARK: - 导入 / 移入

    func importVideos(from urls: [URL], toVault: Bool) async {
        let targetFolder = toVault ? vaultURL : videosURL
        let crypto = self.crypto
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                var failure: String?
                for url in urls {
                    let didAccess = url.startAccessingSecurityScopedResource()
                    defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
                    do {
                        let data = try Data(contentsOf: url)
                        let originalName = url.lastPathComponent
                        let name = toVault ? originalName + ".vvenc" : originalName
                        let target = targetFolder.appendingPathComponent(Self.uniqueFileName(name, in: targetFolder))
                        let output = toVault ? try crypto.encrypt(data) : data
                        try output.write(to: target, options: .atomic)
                    } catch {
                        failure = "导入失败：\(error.localizedDescription)"
                    }
                }
                DispatchQueue.main.async { [weak self] in
                    if let failure { self?.errorMessage = failure }
                    self?.refresh()
                    continuation.resume()
                }
            }
        }
    }

    func moveToVault(_ item: VideoItem) throws {
        guard !item.isEncrypted else { return }
        guard let src = sourceURL(for: item) else { throw VaultError.fileNotFound }
        let data = try Data(contentsOf: src)
        let enc = try crypto.encrypt(data)
        let target = vaultURL.appendingPathComponent(Self.uniqueFileName(item.name + ".vvenc", in: vaultURL))
        try enc.write(to: target, options: .atomic)
        try? fm.removeItem(at: src)
        refresh()
    }

    func moveToPlain(_ item: VideoItem) throws {
        guard item.isEncrypted else { return }
        guard let src = sourceURL(for: item) else { throw VaultError.fileNotFound }
        let enc = try Data(contentsOf: src)
        let plain = try crypto.decrypt(enc)
        let target = videosURL.appendingPathComponent(Self.uniqueFileName(item.name, in: videosURL))
        try plain.write(to: target, options: .atomic)
        try? fm.removeItem(at: src)
        refresh()
    }

    // MARK: - 删除

    func delete(_ item: VideoItem) {
        if let url = sourceURL(for: item) {
            try? fm.removeItem(at: url)
        }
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

    private static func uniqueFileName(_ name: String, in folder: URL) -> String {
        let fm = FileManager.default
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = name
        var index = 1
        while fm.fileExists(atPath: folder.appendingPathComponent(candidate).path) {
            candidate = ext.isEmpty ? "\(base) (\(index))" : "\(base) (\(index)).\(ext)"
            index += 1
        }
        return candidate
    }
}
