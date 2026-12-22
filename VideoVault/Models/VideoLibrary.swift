import Foundation
import AVFoundation
import SwiftUI

/// 管理三类文件夹：
/// - App 自带文件夹：<Documents>/XSPlayer/Videos/（打开 App 即创建，「文件」App 中可移入视频）
/// - 用户授权文件夹：通过文件夹选择器授权并持久化 bookmark，重启后仍可访问
/// - 私密文件夹：<Documents>/XSPlayer/.Private/（隐藏目录，AES-256-GCM 加密，.vvenc）
///
/// 刷新策略（无感刷新）：
/// - 扫描放在后台队列执行，主线程只做「差异更新」，内容没变就不发布；
/// - 每条视频的 id 由来源 + 相对路径稳定生成，列表行身份不变，不闪烁、不重置滚动位置。
///
/// 私密性策略（参考 MX Player / VLC 等开源播放器的隐藏加密目录做法）：
/// - 移入私密文件夹 = 加密写入 .Private 后【删除原明文文件】，删除失败则回滚并报错，绝不留下可播放的明文副本；
/// - .Private 以点开头，iOS「文件」App 不显示隐藏目录；其中文件均为 .vvenc 密文，无法被识别为视频；
/// - 播放私密视频产生的临时解密文件在退出播放页 / 切集 / 下次启动时立即删除。
final class VideoLibrary: ObservableObject {
    static let shared = VideoLibrary()

    @Published var plainVideos: [VideoItem] = []
    @Published var vaultVideos: [VideoItem] = []
    @Published var authorizedFolders: [AuthorizedFolder] = []
    @Published var errorMessage: String?

    private let fm = FileManager.default
    private let crypto = CryptoManager.shared
    private let bookmarksKey = "vv.authorizedFolders"
    private let vaultOriginsKey = "vv.vaultOrigins"

    /// 私密视频 → 移入前原始位置（key 为密文文件名，如 "xxx.mp4.vvenc"）
    private var vaultOrigins: [String: VaultOrigin] = [:]

    /// App 自带根目录名
    static let rootFolderName = "XSPlayer"
    private static let videoExts: Set<String> = ["mp4", "mov", "m4v", "avi", "mkv", "wmv", "flv", "webm"]
    private static let subtitleExts: Set<String> = ["srt", "vtt"]
    private static let vaultFolderName = ".Private"
    private static let legacyVaultFolderName = "Private"

    private var documentsURL: URL {
        fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    /// 媒体根目录：<Documents>/XSPlayer
    var rootURL: URL { documentsURL.appendingPathComponent(Self.rootFolderName, isDirectory: true) }
    var videosURL: URL { rootURL.appendingPathComponent("Videos", isDirectory: true) }
    /// 私密文件夹：隐藏目录，文件 App 不显示
    var vaultURL: URL { rootURL.appendingPathComponent(Self.vaultFolderName, isDirectory: true) }
    private var legacyVaultURL: URL { rootURL.appendingPathComponent(Self.legacyVaultFolderName, isDirectory: true) }

    /// 已解析并处于访问状态的授权文件夹 URL（主线程读写）
    private var resolvedFolderURLs: [UUID: URL] = [:]

    // 后台扫描状态（仅在主线程访问）
    private let scanQueue = DispatchQueue(label: "com.coolio.xsplayer.library.scan", qos: .userInitiated)
    private var isScanning = false
    private var needsRescan = false

    private init() {
        prepareFolders()
        clearTemporaryFiles()
        restoreAuthorizedFolders()
        restoreVaultOrigins()
        refresh()
    }

    // MARK: - 私密原始位置持久化

    private func restoreVaultOrigins() {
        guard let data = UserDefaults.standard.data(forKey: vaultOriginsKey),
              let decoded = try? JSONDecoder().decode([String: VaultOrigin].self, from: data) else { return }
        vaultOrigins = decoded
    }

    private func persistVaultOrigins() {
        guard let data = try? JSONEncoder().encode(vaultOrigins) else { return }
        UserDefaults.standard.set(data, forKey: vaultOriginsKey)
    }

    // MARK: - 文件夹准备 / 迁移

    private func prepareFolders() {
        for url in [rootURL, videosURL, vaultURL] where !fm.fileExists(atPath: url.path) {
            try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        }
        migrateLegacyVaultIfNeeded()
        excludeVaultFromBackup()
    }

    /// 旧版本私密目录名为 Private（在文件 App 中可见），迁移到隐藏目录 .Private。
    private func migrateLegacyVaultIfNeeded() {
        guard fm.fileExists(atPath: legacyVaultURL.path) else { return }
        if let files = try? fm.contentsOfDirectory(at: legacyVaultURL, includingPropertiesForKeys: nil) {
            for file in files {
                let dst = vaultURL.appendingPathComponent(file.lastPathComponent)
                if !fm.fileExists(atPath: dst.path) {
                    try? fm.moveItem(at: file, to: dst)
                }
            }
        }
        try? fm.removeItem(at: legacyVaultURL)
    }

    private func excludeVaultFromBackup() {
        var url = vaultURL
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    func prepareAndScan() {
        prepareFolders()
        refresh()
    }

    func documentsDirectoryDescription() -> String { rootURL.path }

    // MARK: - 授权文件夹（bookmark 持久化）

    /// 由 FolderPicker 选中文件夹后调用：保存 bookmark、立即解析访问、刷新。
    @discardableResult
    func authorizeFolder(_ url: URL) -> (name: String, error: String?) {
        do {
            let data = try url.bookmarkData(
                options: [.minimalBookmark],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            return authorizeFolder(url: url, bookmarkData: data)
        } catch {
            return (url.lastPathComponent, "授权文件夹失败：\(error.localizedDescription)")
        }
    }

    /// 由 FolderPicker 在用户选中当下生成 bookmark 后调用。
    /// 关键：不依赖选择器给的 URL 的临时权限，而是用 bookmark 立即解析出一个新的
    /// 安全作用域 URL 并保持访问，然后同步写入 UserDefaults。这样即使选择器随即关闭、
    /// App 重启，授权文件夹仍然可用。
    /// 不再校验 isDirectoryKey：选择器已限定 [.folder]，某些文件提供者下资源值读取会失败，
    /// 之前正是这个校验把合法文件夹误拒，导致「选了但保存不了」。
    /// 返回 nil error 表示保存成功。
    @discardableResult
    func authorizeFolder(url: URL, bookmarkData data: Data) -> (name: String, error: String?) {
        var stale = false
        let resolved: URL
        if let resolvedURL = try? URL(
            resolvingBookmarkData: data,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &stale
        ) {
            resolved = resolvedURL
        } else {
            // 解析失败也先把选择器的 URL 用起来，bookmark 照样落盘，下次启动再解析
            resolved = url
        }
        // 保持访问（结果存入 resolvedFolderURLs；后续扫描/播放都走这个地址）
        let didAccess = resolved.startAccessingSecurityScopedResource()

        let name: String = {
            let n = resolved.lastPathComponent
            if !n.isEmpty { return n }
            return url.lastPathComponent.isEmpty ? "授权文件夹" : url.lastPathComponent
        }()

        // stale 时顺手重签 bookmark
        let storedData: Data
        if stale, let fresh = try? resolved.bookmarkData(
            options: [.minimalBookmark],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) {
            storedData = fresh
        } else {
            storedData = data
        }

        // 去重：优先按解析后的真实路径，其次按名称，更新为最新 bookmark
        let existingIndex = authorizedFolders.firstIndex { folder in
            if let old = resolvedFolderURLs[folder.id],
               old.standardizedFileURL.path == resolved.standardizedFileURL.path {
                return true
            }
            return folder.name == name
        }
        if let index = existingIndex {
            let old = authorizedFolders[index]
            if let oldURL = resolvedFolderURLs[old.id],
               oldURL.standardizedFileURL != resolved.standardizedFileURL {
                oldURL.stopAccessingSecurityScopedResource()
            }
            authorizedFolders[index] = AuthorizedFolder(id: old.id, name: name, bookmarkData: storedData)
            resolvedFolderURLs[old.id] = resolved
        } else {
            let folder = AuthorizedFolder(id: UUID(), name: name, bookmarkData: storedData)
            authorizedFolders.append(folder)
            resolvedFolderURLs[folder.id] = resolved
        }

        _ = didAccess
        // 立即落盘，后续页面关闭/重启都不会丢
        persistBookmarks()
        refresh()
        return (name, nil)
    }

    func removeAuthorizedFolder(_ folder: AuthorizedFolder) {
        authorizedFolders.removeAll { $0.id == folder.id }
        resolvedFolderURLs[folder.id]?.stopAccessingSecurityScopedResource()
        resolvedFolderURLs[folder.id] = nil
        persistBookmarks()
        if Thread.isMainThread {
            plainVideos.removeAll {
                if case .authorized(let id) = $0.source { return id == folder.id }
                return false
            }
        }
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
        if a.directoryPath != b.directoryPath {
            return a.directoryPath.localizedStandardCompare(b.directoryPath) == .orderedAscending
        }
        return a.name.localizedStandardCompare(b.name) == .orderedAscending
    }

    /// 递归扫描文件夹（含任意层子目录），保留相对路径；可安全地在后台线程调用。
    /// 普通来源只识别视频扩展名；私密来源只识别 .vvenc 密文。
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
            // Apple《Providing access to directories》示例：枚举子项时逐项开启安全作用域访问
            // （自有沙盒目录返回 false，无副作用；文件提供者目录子项需要它才能读到元数据）
            let itemScoped = url.startAccessingSecurityScopedResource()
            defer { if itemScoped { url.stopAccessingSecurityScopedResource() } }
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

    // MARK: - 递归文件夹浏览（MX Player 风格）

    private func pool(for source: VideoSource) -> [VideoItem] {
        switch source {
        case .own:
            return plainVideos.filter { if case .own = $0.source { return true } else { return false } }
        case .authorized(let folderID):
            return plainVideos.filter {
                if case .authorized(let id) = $0.source { return id == folderID } else { return false }
            }
        case .vault:
            return vaultVideos
        }
    }

    /// 当前目录下的直接视频 + 直接子文件夹（只包含含有视频的文件夹，按递归扫描结果聚合）。
    func contents(of source: VideoSource, at path: String) -> (folders: [MediaFolder], videos: [VideoItem]) {
        let all = pool(for: source)
        let current = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        var direct: [VideoItem] = []
        var childNames = Set<String>()
        let prefix = current.isEmpty ? "" : current + "/"

        for item in all {
            let dir = item.directoryPath
            if dir == current {
                direct.append(item)
                continue
            }
            guard dir.hasPrefix(prefix) else { continue }
            let rest = String(dir.dropFirst(prefix.count))
            guard let first = rest.split(separator: "/").first else { continue }
            childNames.insert(String(first))
        }

        let folders = childNames.map { name -> MediaFolder in
            let childPath = current.isEmpty ? name : current + "/" + name
            return folderSummary(source: source, at: childPath, name: name)
        }
        return (folders: folders, videos: direct)
    }

    /// 根目录文件夹列表：本地媒体库（我的视频） + 每个授权文件夹。
    func rootFolders() -> [MediaFolder] {
        var list: [MediaFolder] = [folderSummary(source: .own, at: "", name: "我的视频")]
        for folder in authorizedFolders {
            list.append(folderSummary(source: .authorized(folder.id), at: "", name: folder.name))
        }
        return list
    }

    /// 文件夹列表：平铺所有「直接含视频」的目录（跨来源、不逐层嵌套）。
    /// 例如 Videos/download 下直接有 1 个视频、并有两个子文件夹各 1 个视频时，
    /// 列表平铺为 download（1 个视频）、文件夹1（1 个视频）、文件夹2（1 个视频）三行；
    /// name 只显示文件夹自己的名字，计数/大小只算直属视频，和点进去看到的列表完全一致。
    func allVideoFolders() -> [MediaFolder] {
        // 按「来源 + 所在目录」聚合直属视频
        var buckets: [String: (source: VideoSource, dir: String, items: [VideoItem])] = [:]
        var order: [String] = []
        for item in plainVideos {
            let key = item.source.key + "|" + item.directoryPath
            if buckets[key] == nil {
                buckets[key] = (item.source, item.directoryPath, [])
                order.append(key)
            }
            buckets[key]?.items.append(item)
        }

        var result: [MediaFolder] = []
        for key in order {
            guard let bucket = buckets[key] else { continue }
            let dir = bucket.dir
            let displayName: String
            if dir.isEmpty {
                switch bucket.source {
                case .own: displayName = "我的视频"
                case .authorized(let id):
                    displayName = authorizedFolders.first(where: { $0.id == id })?.name ?? "授权文件夹"
                case .vault: displayName = "私密"
                }
            } else {
                displayName = (dir as NSString).lastPathComponent
            }
            let members = bucket.items
            result.append(MediaFolder(
                id: key,
                name: displayName,
                path: dir,
                source: bucket.source,
                videoCount: members.count,
                totalSize: members.reduce(Int64(0)) { $0 + $1.size },
                latestDate: members.map { $0.createdAt }.max() ?? Date(timeIntervalSince1970: 0)
            ))
        }

        // 授权文件夹即使暂时没有直属视频也保留一行，方便在列表里管理 / 移除授权
        for folder in authorizedFolders {
            let key = VideoSource.authorized(folder.id).key + "|"
            if buckets[key] == nil {
                result.append(MediaFolder(
                    id: key,
                    name: folder.name,
                    path: "",
                    source: .authorized(folder.id),
                    videoCount: 0,
                    totalSize: 0,
                    latestDate: Date(timeIntervalSince1970: 0)
                ))
            }
        }
        return result
    }

    /// 某个文件夹【直属】的视频：不含子文件夹（子文件夹会作为独立一行出现在文件夹列表里）。
    func videosInFolder(source: VideoSource, path: String) -> [VideoItem] {
        let normalized = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return pool(for: source).filter { $0.directoryPath == normalized }
    }

    private func folderSummary(source: VideoSource, at path: String, name: String) -> MediaFolder {
        let normalized = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let all = pool(for: source)
        let members: [VideoItem]
        if normalized.isEmpty {
            members = all
        } else {
            let prefix = normalized + "/"
            members = all.filter {
                let dir = $0.directoryPath
                return dir == normalized || dir.hasPrefix(prefix)
            }
        }
        let latest = members.map { $0.createdAt }.max() ?? Date(timeIntervalSince1970: 0)
        return MediaFolder(
            id: source.key + "|" + normalized,
            name: name,
            path: normalized,
            source: source,
            videoCount: members.count,
            totalSize: members.reduce(Int64(0)) { $0 + $1.size },
            latestDate: latest
        )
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
        let dir = item.directoryPath
        let sameDir = pool.filter { $0.directoryPath == dir }
        return sameDir.isEmpty ? pool : sameDir
    }

    /// 旧版分组接口（保留兼容）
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

    // MARK: - 导入 / 私密移动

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

    /// 移入私密文件夹：加密写入隐藏目录后【真正删除原位置明文】。
    /// 删除失败会回滚密文并抛错，保证本地文件夹里不会残留可播放的明文副本。
    func moveToVault(_ item: VideoItem) throws {
        try moveToVaultCore(item)
        if Thread.isMainThread {
            plainVideos.removeAll { $0.id == item.id }
        }
        refresh()
    }

    /// 批量移入私密文件夹（长按文件夹 / 多选批量）：逐个加密并删除原文件，全部结束后只刷新一次。
    /// 某个文件失败不影响其余文件；返回成功/失败数量与首个错误描述。
    @discardableResult
    func moveToVaultBatch(_ items: [VideoItem]) -> (moved: Int, failed: Int, firstError: String?) {
        var movedIDs = Set<String>()
        var moved = 0
        var failed = 0
        var firstError: String?
        for item in items where !item.isEncrypted {
            do {
                try moveToVaultCore(item)
                movedIDs.insert(item.id)
                moved += 1
            } catch {
                failed += 1
                if firstError == nil { firstError = error.localizedDescription }
            }
        }
        if Thread.isMainThread, !movedIDs.isEmpty {
            plainVideos.removeAll { movedIDs.contains($0.id) }
        }
        if moved > 0 || failed > 0 { refresh() }
        return (moved: moved, failed: failed, firstError: firstError)
    }

    /// 单个视频移入私密的执行体（不更新内存列表、不触发刷新）。
    private func moveToVaultCore(_ item: VideoItem) throws {
        guard !item.isEncrypted else { return }
        guard let src = sourceURL(for: item) else { throw VaultError.fileNotFound }
        let didAccess = src.startAccessingSecurityScopedResource()
        defer { if didAccess { src.stopAccessingSecurityScopedResource() } }
        guard fm.fileExists(atPath: src.path) else { throw VaultError.fileNotFound }

        let data = try Data(contentsOf: src)
        let enc = try crypto.encrypt(data)
        let encName = Self.uniqueFileName(item.name + ".vvenc", in: vaultURL)
        let target = vaultURL.appendingPathComponent(encName)
        try enc.write(to: target, options: .atomic)
        do {
            try fm.removeItem(at: src)
        } catch {
            // 回滚：源文件删不掉就不保留密文，避免出现「本地还在」的假私密
            try? fm.removeItem(at: target)
            throw VaultError.moveFailed("移入失败：无法从原位置移除视频（\(error.localizedDescription)）")
        }
        // 记录原始位置，移出时精确还原（含子目录 / 授权文件夹）
        vaultOrigins[encName] = VaultOrigin(source: item.source, relativePath: item.relativePath, name: item.name)
        persistVaultOrigins()
    }

    /// 移出私密文件夹：解密后还原到移入前的原始路径。
    /// - 原文件在自有媒体库子目录：还原到 Videos/<原相对路径>
    /// - 原文件在授权文件夹：还原到该授权文件夹 <原相对路径>；若授权已失效则降级回自有库并提示
    func moveToPlain(_ item: VideoItem) throws {
        guard item.isEncrypted else { return }
        guard let src = sourceURL(for: item) else { throw VaultError.fileNotFound }
        guard fm.fileExists(atPath: src.path) else { throw VaultError.fileNotFound }
        let enc = try Data(contentsOf: src)
        let plain = try crypto.decrypt(enc)

        // 计算还原目标：优先原始位置
        let origin = vaultOrigins[item.relativePath]
        let restore = restoreDestination(for: item, origin: origin)
        let target = restore.url
        if restore.needsAccess {
            _ = restore.root.startAccessingSecurityScopedResource()
        }
        defer {
            if restore.needsAccess {
                restore.root.stopAccessingSecurityScopedResource()
            }
        }
        if restore.usedFallback {
            errorMessage = "原授权文件夹不可访问，已放回本地媒体库"
        }

        // 确保中间目录存在（原相对路径可能含子目录）
        let parent = target.deletingLastPathComponent()
        try? fm.createDirectory(at: parent, withIntermediateDirectories: true)
        try plain.write(to: target, options: .atomic)
        do {
            try fm.removeItem(at: src)
        } catch {
            try? fm.removeItem(at: target)
            throw VaultError.moveFailed("移出失败：无法删除私密文件（\(error.localizedDescription)）")
        }
        vaultOrigins.removeValue(forKey: item.relativePath)
        persistVaultOrigins()
        if Thread.isMainThread {
            vaultVideos.removeAll { $0.id == item.id }
        }
        refresh()
    }

    /// 计算私密视频移出后的还原目标。
    private func restoreDestination(for item: VideoItem, origin: VaultOrigin?) -> (url: URL, root: URL, needsAccess: Bool, usedFallback: Bool) {
        let name = origin?.name ?? item.name
        if let origin {
            switch origin.source {
            case .own:
                let root = videosURL
                let target = root.appendingPathComponent(origin.relativePath)
                return (uniqueTarget(target, in: root), root, false, false)
            case .authorized(let folderID):
                if let folderRoot = resolvedFolderURLs[folderID] {
                    let target = folderRoot.appendingPathComponent(origin.relativePath)
                    return (uniqueTarget(target, in: folderRoot), folderRoot, true, false)
                }
                // 授权失效：降级回自有库
                let target = videosURL.appendingPathComponent(origin.relativePath)
                return (uniqueTarget(target, in: videosURL), videosURL, false, true)
            case .vault:
                break
            }
        }
        // 没有原始记录（旧数据）：放回自有库根目录
        let target = videosURL.appendingPathComponent(Self.uniqueFileName(name, in: videosURL))
        return (target, videosURL, false, false)
    }

    /// 若目标路径已存在同名文件，则在同一目录生成一个不冲突的名字。
    private func uniqueTarget(_ target: URL, in root: URL) -> URL {
        guard !fm.fileExists(atPath: target.path) else {
            return root.appendingPathComponent(Self.uniqueFileName(target.lastPathComponent, in: target.deletingLastPathComponent()))
        }
        return target
    }

    // MARK: - 删除

    func delete(_ item: VideoItem) {
        deleteCore(item)
        if Thread.isMainThread {
            plainVideos.removeAll { $0.id == item.id }
            vaultVideos.removeAll { $0.id == item.id }
        }
        refresh()
    }

    /// 批量删除（多选）：逐个删除后只刷新一次。
    func deleteBatch(_ items: [VideoItem]) {
        guard !items.isEmpty else { return }
        var ids = Set<String>()
        for item in items {
            deleteCore(item)
            ids.insert(item.id)
        }
        if Thread.isMainThread {
            plainVideos.removeAll { ids.contains($0.id) }
            vaultVideos.removeAll { ids.contains($0.id) }
        }
        refresh()
    }

    private func deleteCore(_ item: VideoItem) {
        if let url = sourceURL(for: item) {
            let didAccess = url.startAccessingSecurityScopedResource()
            try? fm.removeItem(at: url)
            if didAccess { url.stopAccessingSecurityScopedResource() }
        }
    }

    func deleteAll(inVault: Bool) {
        let folder = inVault ? vaultURL : videosURL
        guard let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
        for url in files { try? fm.removeItem(at: url) }
        if Thread.isMainThread {
            if inVault { vaultVideos = [] } else { plainVideos = [] }
        }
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

    /// 按稳定 ID 查找视频（本地列表优先，其次私密列表）；供「继续播放」恢复上次播放的视频。
    func video(withID id: String) -> VideoItem? {
        if let item = plainVideos.first(where: { $0.id == id }) { return item }
        if let item = vaultVideos.first(where: { $0.id == id }) { return item }
        // 兜底：私密记录的 ID 与当前密文文件名写法不一致时，按文件名匹配唯一项
        if id.hasPrefix("vault|") {
            let file = String(id.dropFirst("vault|".count))
            let base = (file as NSString).lastPathComponent
            let plainBase = base.hasSuffix(".vvenc") ? String(base.dropLast(6)) : base
            let matches = vaultVideos.filter { $0.relativePath == file || $0.name == plainBase || $0.name == base }
            if matches.count == 1 { return matches[0] }
        }
        return nil
    }

    /// 生成可播放的临时 URL；私密视频会解密到临时目录，播放页退出时必须调用 removeTemporaryFile 删除。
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

    func removeTemporaryFile(_ url: URL?) {
        guard let url else { return }
        try? fm.removeItem(at: url)
    }

    /// 查找视频同目录下的外部字幕文件（.srt / .vtt）。
    /// 与视频同名的排最前（自动启用），其余按名称排序供手动选择。
    /// 私密视频（密文，无明文同目录）不查找。
    func externalSubtitleURLs(for item: VideoItem) -> [URL] {
        guard !item.isEncrypted else { return [] }
        guard let src = sourceURL(for: item) else { return [] }
        let dir = src.deletingLastPathComponent()
        let didAccess = dir.startAccessingSecurityScopedResource()
        defer { if didAccess { dir.stopAccessingSecurityScopedResource() } }
        guard let files = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        let base = (item.name as NSString).deletingPathExtension.lowercased()
        let subs = files.filter {
            Self.subtitleExts.contains($0.pathExtension.lowercased())
                && (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile != false
        }
        return subs.sorted { a, b in
            let aMatch = a.deletingPathExtension().lastPathComponent.lowercased() == base
            let bMatch = b.deletingPathExtension().lastPathComponent.lowercased() == base
            if aMatch != bMatch { return aMatch }
            return a.lastPathComponent.localizedStandardCompare(b.lastPathComponent) == .orderedAscending
        }
    }

    /// 预判视频是否横屏：在进入播放页前读取视频轨道的自然尺寸（含旋转变换）。
    /// iOS 上 AVAsset.naturalSize 不可用，必须用视频轨道的 naturalSize + preferredTransform。
    func isLandscapeVideo(_ item: VideoItem) -> Bool {
        guard let url = try? temporaryPlaybackURL(for: item) else { return false }
        defer { removeTemporaryFile(url) }
        let asset = AVAsset(url: url)
        guard let track = asset.tracks(withMediaType: .video).first else { return false }
        let size = track.naturalSize.applying(track.preferredTransform)
        return abs(size.width) > abs(size.height)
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
