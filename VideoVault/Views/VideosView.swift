import SwiftUI
import UIKit
import UniformTypeIdentifiers
import PhotosUI
import CoreTransferable

/// 我的视频：文件夹优先的本地媒体库浏览器。
/// - 顶部概览卡（本地媒体库 + 导入视频 / 从相册导入）
/// - 文件夹列表：平铺所有「直接含视频」的文件夹（如 download、文件夹1、文件夹2），可排序；
///   计数与大小只算直属视频；长按文件夹可把该文件夹下全部视频移入私密文件夹
/// - 点进文件夹只显示该文件夹自己的视频（子文件夹各自成行）
/// - 右下角「继续播放」悬浮按钮：从最近的播放记录继续（本地 / 授权 / 私密都支持）
/// - 每次进入页面都会在后台静默递归扫描刷新，内容不变不重绘、不闪烁
struct VideosView: View {
    @EnvironmentObject private var library: VideoLibrary
    @EnvironmentObject private var crypto: CryptoManager
    @EnvironmentObject private var progress: PlaybackProgressStore

    @AppStorage("vv.sort.field") private var sortFieldRaw = MediaSortField.name.rawValue
    @AppStorage("vv.sort.ascending") private var sortAscending = true

    @State private var showImporter = false
    @State private var showFolderPicker = false
    @State private var isImporting = false
    @State private var photoSelection: [PhotosPickerItem] = []
    @State private var showPrivate = false
    @State private var playing: VideoItem?
    @State private var toast: String?
    @State private var logoPressCount = 0
    @State private var pendingVaultMove: VaultBatchRequest?

    private var sortField: MediaSortField {
        MediaSortField(rawValue: sortFieldRaw) ?? .name
    }

    /// 所有直接含视频的文件夹（平铺，跨来源）
    private var sortedAllFolders: [MediaFolder] {
        sortedFolders(library.allVideoFolders(), field: sortField, ascending: sortAscending)
    }

    /// 最近一次未看完的播放记录（fraction 0.01~0.995），本地 / 私密视频都能恢复
    private var continueItem: VideoItem? {
        let candidates = progress.records
            .filter { $0.value.fraction > 0.01 && $0.value.fraction < 0.995 }
            .sorted { $0.value.updatedAt > $1.value.updatedAt }
        for (id, record) in candidates {
            if let item = library.video(withID: id) { return item }

            // 记录里保存过名称与来源：优先在对应来源里按名称找回
            if let name = record.videoName, !name.isEmpty {
                let preferred = record.sourceKey == VideoSource.vault.key
                    ? library.vaultVideos : library.plainVideos
                let match = { (pool: [VideoItem]) -> VideoItem? in
                    pool.first { $0.name == name || $0.name + ".vvenc" == name }
                }
                if let item = match(preferred) { return item }
                let other = record.sourceKey == VideoSource.vault.key
                    ? library.plainVideos : library.vaultVideos
                if let item = match(other) { return item }
            }

            // 最后按 ID 尾部的相对路径 / 文件名兜底（私密视频密文文件名带 .vvenc）
            let tail = (id as NSString).lastPathComponent
            let plainName = tail.hasSuffix(".vvenc") ? String(tail.dropLast(6)) : tail
            if let item = library.vaultVideos.first(where: { $0.name == plainName || $0.relativePath == tail }) { return item }
            if let item = library.plainVideos.first(where: { $0.name == plainName || $0.relativePath == tail }) { return item }
        }
        return nil
    }

    private var toastBinding: Binding<Bool> {
        Binding(get: { toast != nil }, set: { if !$0 { toast = nil } })
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { library.errorMessage != nil }, set: { if !$0 { library.errorMessage = nil } })
    }

    /// 进入播放前按视频宽高比预锁方向，避免「先竖屏再旋转」的闪跳。
    private func play(_ item: VideoItem) {
        OrientationControl.prepareForPlayback(landscape: library.isLandscapeVideo(item))
        playing = item
    }

    // MARK: - Body

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            ScrollView {
                LazyVStack(spacing: 10) {
                    headerCard
                    sortStatusRow
                    ForEach(sortedAllFolders) { folder in
                        folderRow(folder)
                    }
                    if library.plainVideos.isEmpty && library.authorizedFolders.isEmpty {
                        emptyHintCard
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 96)
            }
            .background {
                ZStack {
                    Color(.systemGroupedBackground)
                    LinearGradient(
                        colors: [DS.accent.opacity(0.08), Color.clear],
                        startPoint: .top, endPoint: .center
                    )
                }
                .ignoresSafeArea()
            }

            // 继续播放悬浮按钮
            if let item = continueItem {
                Button { play(item) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "play.fill").font(.system(size: 14, weight: .bold))
                        Text("继续播放").font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 13)
                    .background(DS.accent, in: Capsule())
                    .shadow(color: DS.accent.opacity(0.35), radius: 10, y: 4)
                }
                .buttonStyle(.plain)
                .padding(.trailing, 20)
                .padding(.bottom, 24)
                .transition(.scale.combined(with: .opacity))
            }

            if isImporting {
                ZStack {
                    Color.black.opacity(0.45).ignoresSafeArea()
                    VStack(spacing: 14) {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .scaleEffect(1.3)
                        Text("正在导入视频…")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                    }
                    .padding(28)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .transition(.opacity)
            }
        }
        .navigationTitle("我的视频")
        .navigationBarTitleDisplayMode(.large)
        .toolbar { toolbar }
        .navigationDestination(for: FolderRoute.self) { route in
            FolderBrowserView(route: route)
        }
        .onAppear {
            library.prepareAndScan()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            library.refresh()
        }
        .onChange(of: photoSelection) { _, picks in
            guard !picks.isEmpty else { return }
            photoSelection = []
            isImporting = true
            Task { await importFromPhotos(picks) }
        }
        .sheet(isPresented: $showPrivate) {
            NavigationStack { VaultView() }
        }
        .sheet(item: $pendingVaultMove) { request in
            MoveToPrivateSheet(batch: request.items, subtitle: request.subtitle) { moved, failed, firstError in
                pendingVaultMove = nil
                toast = vaultResultMessage(moved: moved, failed: failed, firstError: firstError)
            }
            .presentationDetents([.medium])
        }
        .sheet(isPresented: $showImporter) {
            VideoFilePicker { urls in
                showImporter = false
                guard !urls.isEmpty else { return }
                isImporting = true
                Task { await importFiles(urls) }
            } onDismiss: {
                showImporter = false
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: $showFolderPicker) {
            FolderPicker { url in
                library.authorizeFolder(url)
                showFolderPicker = false
            } onReject: { message in
                library.errorMessage = message
                showFolderPicker = false
            } onDismiss: {
                showFolderPicker = false
            }
            .ignoresSafeArea()
        }
        .fullScreenCover(item: $playing) { item in
            PlayerScreen(item: item) { playing = nil }
        }
        .alert("提示", isPresented: toastBinding) {
            Button("好", role: .cancel) {}
        } message: {
            Text(toast ?? "")
        }
        .alert("提示", isPresented: errorBinding) {
            Button("好", role: .cancel) {}
        } message: {
            Text(library.errorMessage ?? "")
        }
    }

    // MARK: - 顶部概览（「本地媒体库」）

    private var headerCard: some View {
        GlassCard(cornerRadius: DS.corner, padding: 14) {
            VStack(spacing: 14) {
                HStack(spacing: 12) {
                    // 私密文件夹入口保持隐蔽：连点 5 次或长按图标进入（设置页内另有明确入口）
                    Button {
                        logoPressCount += 1
                        if logoPressCount >= 5 {
                            logoPressCount = 0
                            showPrivate = true
                        }
                    } label: {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(DS.accent.opacity(0.15))
                            Image(systemName: "film.stack.fill")
                                .font(.title3)
                                .foregroundStyle(DS.accent)
                        }
                        .frame(width: 46, height: 46)
                    }
                    .buttonStyle(.plain)
                    .onLongPressGesture(minimumDuration: 1.0) { showPrivate = true }

                    VStack(alignment: .leading, spacing: 3) {
                        Text("本地媒体库").font(.headline)
                        Text("\(library.plainVideos.count) 个视频 · \(library.authorizedFolders.count) 个授权文件夹")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 10) {
                    QuickActionButton(title: "导入视频", systemImage: "square.and.arrow.down", prominent: true) {
                        showImporter = true
                    }
                    PhotosPicker(selection: $photoSelection, maxSelectionCount: 20, matching: .videos) {
                        QuickActionLabel(title: "从相册导入", systemImage: "photo.on.rectangle.angled", prominent: false)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var sortStatusRow: some View {
        HStack {
            Text("文件夹")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer()
            Label("按\(sortField.title)\(sortAscending ? "升序" : "降序")", systemImage: sortAscending ? "arrow.up" : "arrow.down")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 4)
        .padding(.top, 2)
    }

    @ViewBuilder
    private func folderRow(_ folder: MediaFolder) -> some View {
        NavigationLink(value: FolderRoute(source: folder.source, path: folder.path, title: folder.name)) {
            FolderRow(folder: folder)
        }
        .buttonStyle(.plain)
        .contextMenu {
            if case .authorized(_) = folder.source,
               let authorized = library.authorizedFolders.first(where: { folder.source == .authorized($0.id) }) {
                Button(role: .destructive) {
                    library.removeAuthorizedFolder(authorized)
                } label: {
                    Label("移除授权文件夹", systemImage: "minus.circle")
                }
            }
        }
    }

    private var emptyHintCard: some View {
        GlassCard(cornerRadius: DS.corner, padding: 14) {
            VStack(spacing: 10) {
                Image(systemName: "film").font(.system(size: 34)).foregroundStyle(.secondary)
                Text("还没有视频").font(.headline)
                Text("点上方「导入视频」或「从相册导入」；也可以在「文件」App 的「我的 iPhone › XSPlayer › Videos」里放入视频，或到设置里授权文件夹。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
        }
        .padding(.top, 6)
    }

    // MARK: - 动作

    /// 从文件选择器导入视频（带 loading）。
    @MainActor
    private func importFiles(_ urls: [URL]) async {
        defer { isImporting = false }
        await library.importVideos(from: urls, toVault: false)
    }

    /// 从系统相册导入视频（复制到本地媒体库）。
    @MainActor
    private func importFromPhotos(_ picks: [PhotosPickerItem]) async {
        defer { isImporting = false }
        var urls: [URL] = []
        for pick in picks {
            if let movie = try? await pick.loadTransferable(type: PhotoMovie.self) {
                urls.append(movie.url)
            }
        }
        guard !urls.isEmpty else {
            toast = "未能读取所选视频"
            return
        }
        await library.importVideos(from: urls, toVault: false)
        for url in urls { library.removeTemporaryFile(url) }
        toast = "已从相册导入 \(urls.count) 个视频"
    }

    // MARK: - 工具栏（排序 + 右上角设置）

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            SortMenu()
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button { showFolderPicker = true } label: {
                Image(systemName: "folder.badge.plus")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 36, height: 36)
            }
            .accessibilityLabel("添加授权文件夹")
        }
        ToolbarItem(placement: .topBarTrailing) {
            NavigationLink {
                SettingsView()
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 36, height: 36)
            }
            .accessibilityLabel("设置")
        }
    }
}

// MARK: - 文件夹内视频列表（只显示该文件夹直属视频）

struct FolderBrowserView: View {
    let route: FolderRoute

    @EnvironmentObject private var library: VideoLibrary
    @EnvironmentObject private var crypto: CryptoManager

    @AppStorage("vv.sort.field") private var sortFieldRaw = MediaSortField.name.rawValue
    @AppStorage("vv.sort.ascending") private var sortAscending = true

    @State private var playing: VideoItem?
    @State private var pendingVaultMove: VaultBatchRequest?
    @State private var toast: String?

    // 多选批量操作
    @State private var isSelecting = false
    @State private var selectedIDs: Set<String> = []
    @State private var showDeleteConfirm = false

    private var sortField: MediaSortField {
        MediaSortField(rawValue: sortFieldRaw) ?? .name
    }

    private var toastBinding: Binding<Bool> {
        Binding(get: { toast != nil }, set: { if !$0 { toast = nil } })
    }

    private var videos: [VideoItem] {
        sortedVideos(library.videosInFolder(source: route.source, path: route.path), field: sortField, ascending: sortAscending)
    }

    private var selectedItems: [VideoItem] {
        videos.filter { selectedIDs.contains($0.id) }
    }

    private var allSelected: Bool {
        !videos.isEmpty && selectedIDs.count == videos.count
    }

    private func play(_ item: VideoItem) {
        OrientationControl.prepareForPlayback(landscape: library.isLandscapeVideo(item))
        playing = item
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                if videos.isEmpty {
                    emptyCard
                } else {
                    HStack {
                        Text(isSelecting ? "已选 \(selectedIDs.count) / \(videos.count)" : "\(videos.count) 个视频")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(isSelecting ? DS.accent : .secondary)
                        Spacer()
                        if !isSelecting {
                            Label("按\(sortField.title)\(sortAscending ? "升序" : "降序")",
                                  systemImage: sortAscending ? "arrow.up" : "arrow.down")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.bottom, 2)
                    ForEach(videos) { item in
                        videoRow(item)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, isSelecting ? 96 : 36)
        }
        .background {
            ZStack {
                Color(.systemGroupedBackground)
                LinearGradient(
                    colors: [DS.accent.opacity(0.08), Color.clear],
                    startPoint: .top, endPoint: .center
                )
            }
            .ignoresSafeArea()
        }
        .navigationTitle(route.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                SortMenu()
            }
            ToolbarItem(placement: .topBarTrailing) {
                if !videos.isEmpty {
                    Button { toggleSelectionMode() } label: {
                        Image(systemName: isSelecting ? "xmark.circle" : "checkmark.circle")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 34, height: 34)
                            .foregroundStyle(isSelecting ? DS.accent : Color.primary)
                    }
                    .accessibilityLabel(isSelecting ? "完成多选" : "多选")
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if isSelecting && !videos.isEmpty {
                selectionBar
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .fullScreenCover(item: $playing) { item in
            PlayerScreen(item: item) { playing = nil }
        }
        .sheet(item: $pendingVaultMove) { request in
            MoveToPrivateSheet(batch: request.items, subtitle: request.subtitle) { moved, failed, firstError in
                pendingVaultMove = nil
                exitSelection()
                toast = vaultResultMessage(moved: moved, failed: failed, firstError: firstError)
            }
            .presentationDetents([.medium])
        }
        .alert("提示", isPresented: toastBinding) {
            Button("好", role: .cancel) {}
        } message: {
            Text(toast ?? "")
        }
        .confirmationDialog("删除所选 \(selectedItems.count) 个视频？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("删除", role: .destructive) { deleteSelected() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("删除后无法恢复")
        }
        .onChange(of: videos.map(\.id)) { _, ids in
            // 列表变化后清理已不存在的选中项，避免「已选 N」与实际不符
            let valid = Set(ids)
            let pruned = selectedIDs.intersection(valid)
            if pruned != selectedIDs { selectedIDs = pruned }
            if ids.isEmpty && isSelecting { isSelecting = false }
        }
    }

    private var emptyCard: some View {
        GlassCard(cornerRadius: DS.corner, padding: 14) {
            VStack(spacing: 10) {
                Image(systemName: "folder").font(.system(size: 36)).foregroundStyle(.secondary)
                Text("此文件夹没有视频").font(.headline)
                Text("子文件夹里的视频会各自单独列在「我的视频」的文件夹列表里。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
        }
        .padding(.top, 10)
    }

    private var rowChrome: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(.ultraThinMaterial)
    }

    private var rowBorder: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(.quaternary, lineWidth: 0.5)
    }

    @ViewBuilder
    private func videoRow(_ item: VideoItem) -> some View {
        if isSelecting {
            let isSelected = selectedIDs.contains(item.id)
            HStack(spacing: 4) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(isSelected ? DS.accent : Color.secondary)
                    .padding(.leading, 8)
                    .transition(.scale.combined(with: .opacity))
                VideoRow(item: item, showsChevron: false) { toggleSelection(item) }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 7)
            .background { rowChrome }
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(isSelected ? DS.accent.opacity(0.7) : Color.gray.opacity(0.2), lineWidth: isSelected ? 1.5 : 0.5)
            }
            .contentShape(Rectangle())
        } else {
            VideoRow(item: item) { play(item) }
                .padding(.horizontal, 8)
                .padding(.vertical, 7)
                .background { rowChrome }
                .overlay { rowBorder }
                .contextMenu {
                    Button {
                        moveToPrivate(item)
                    } label: {
                        Label("移入私密文件夹", systemImage: "lock")
                    }
                    Button(role: .destructive) {
                        library.delete(item)
                    } label: {
                        Label("删除", systemImage: "trash")
                    }
                }
        }
    }

    /// 多选模式底部操作栏
    private var selectionBar: some View {
        HStack(spacing: 10) {
            Button { toggleSelectAll() } label: {
                Image(systemName: allSelected ? "square" : "checkmark.rectangle.stack")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 44, height: 36)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay { Capsule().strokeBorder(.quaternary, lineWidth: 0.5) }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(allSelected ? "取消全选" : "全选")

            Spacer(minLength: 4)

            Button {
                moveSelectedToPrivate()
            } label: {
                Image(systemName: "lock.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 36)
                    .background(Color.orange, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("移入私密")
            .disabled(selectedIDs.isEmpty)
            .opacity(selectedIDs.isEmpty ? 0.4 : 1)

            Button {
                showDeleteConfirm = true
            } label: {
                Image(systemName: "trash.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 36)
                    .background(Color.red, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("删除")
            .disabled(selectedIDs.isEmpty)
            .opacity(selectedIDs.isEmpty ? 0.4 : 1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .overlay { Capsule().strokeBorder(.quaternary, lineWidth: 0.5) }
        .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    // MARK: - 多选与批量操作

    private func toggleSelectionMode() {
        withAnimation(.easeInOut(duration: 0.18)) {
            isSelecting.toggle()
            if !isSelecting { selectedIDs.removeAll() }
        }
    }

    private func exitSelection() {
        withAnimation(.easeInOut(duration: 0.18)) {
            isSelecting = false
            selectedIDs.removeAll()
        }
    }

    private func toggleSelection(_ item: VideoItem) {
        withAnimation(.easeInOut(duration: 0.12)) {
            if selectedIDs.contains(item.id) {
                selectedIDs.remove(item.id)
            } else {
                selectedIDs.insert(item.id)
            }
        }
    }

    private func toggleSelectAll() {
        withAnimation(.easeInOut(duration: 0.12)) {
            if allSelected {
                selectedIDs.removeAll()
            } else {
                selectedIDs = Set(videos.map(\.id))
            }
        }
    }

    private func deleteSelected() {
        let items = selectedItems
        guard !items.isEmpty else { return }
        library.deleteBatch(items)
        exitSelection()
        toast = "已删除 \(items.count) 个视频"
    }

    private func moveSelectedToPrivate() {
        let items = selectedItems
        guard !items.isEmpty else { return }
        guard crypto.isConfigured else {
            toast = "请先在「设置 → 私密文件夹」中开启"
            return
        }
        if crypto.isUnlocked {
            let result = library.moveToVaultBatch(items)
            exitSelection()
            toast = vaultResultMessage(moved: result.moved, failed: result.failed, firstError: result.firstError)
        } else {
            pendingVaultMove = VaultBatchRequest(items: items, subtitle: "已选 \(items.count) 个视频")
        }
    }

    private func moveToPrivate(_ item: VideoItem) {
        guard crypto.isConfigured else {
            toast = "请先在「设置 → 私密文件夹」中开启"
            return
        }
        if crypto.isUnlocked {
            let result = library.moveToVaultBatch([item])
            toast = vaultResultMessage(moved: result.moved, failed: result.failed, firstError: result.firstError)
        } else {
            pendingVaultMove = VaultBatchRequest(items: [item], subtitle: item.name)
        }
    }
}

// MARK: - 批量移入请求与结果文案

/// 待解锁并批量移入私密文件夹的请求（长按文件夹 / 多选）
struct VaultBatchRequest: Identifiable {
    let id = UUID()
    let items: [VideoItem]
    let subtitle: String
}

/// 批量移入私密文件夹的结果提示文案
func vaultResultMessage(moved: Int, failed: Int, firstError: String?) -> String {
    if moved == 0 {
        return firstError ?? "移入失败"
    }
    if failed == 0 {
        return "已将 \(moved) 个视频移入私密文件夹"
    }
    return "已移入 \(moved) 个，\(failed) 个失败：\(firstError ?? "")"
}

/// 相册选中的视频：复制到临时目录后交给 VideoLibrary 导入（系统给的临时文件在回调结束后会被回收）。
private struct PhotoMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let ext = received.file.pathExtension.isEmpty ? "mp4" : received.file.pathExtension
            let copy = FileManager.default.temporaryDirectory
                .appendingPathComponent("PhotoImport-\(UUID().uuidString).\(ext)")
            try? FileManager.default.removeItem(at: copy)
            try FileManager.default.copyItem(at: received.file, to: copy)
            return PhotoMovie(url: copy)
        }
    }
}

// MARK: - 系统文件选择器（视频导入）

/// 用 UIKit 文稿选择器导入视频：SwiftUI 的 fileImporter 在部分系统上点击无响应，
/// 这里采用与文件夹授权相同的宿主控制器 + 模态弹出方式，稳定可用。
private struct VideoFilePicker: UIViewControllerRepresentable {
    let onPick: ([URL]) -> Void
    let onDismiss: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> VideoFilePickerHostViewController {
        let host = VideoFilePickerHostViewController()
        host.view.backgroundColor = .clear
        let coordinator = context.coordinator
        host.onReady = { hostVC in
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.movie, .video])
            picker.delegate = coordinator
            picker.allowsPickingMultipleItems = true
            DispatchQueue.main.async { hostVC.present(picker, animated: false) }
        }
        return host
    }

    func updateUIViewController(_ uiViewController: VideoFilePickerHostViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let parent: VideoFilePicker
        init(_ parent: VideoFilePicker) { self.parent = parent }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            controller.dismiss(animated: true) { self.parent.onPick(urls) }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            controller.dismiss(animated: true) { self.parent.onDismiss() }
        }
    }
}

/// 透明宿主控制器：viewDidAppear 后弹出真正的视频选择器。
private final class VideoFilePickerHostViewController: UIViewController {
    var onReady: ((UIViewController) -> Void)?
    private var didTrigger = false

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !didTrigger else { return }
        didTrigger = true
        onReady?(self)
    }
}

// MARK: - 组件

private struct SortMenu: View {
    @AppStorage("vv.sort.field") private var fieldRaw = MediaSortField.name.rawValue
    @AppStorage("vv.sort.ascending") private var ascending = true

    private var field: MediaSortField {
        MediaSortField(rawValue: fieldRaw) ?? .name
    }

    var body: some View {
        Menu {
            Section("排序方式") {
                ForEach(MediaSortField.allCases) { item in
                    Button {
                        fieldRaw = item.rawValue
                    } label: {
                        if field == item {
                            Label(item.title, systemImage: "checkmark")
                        } else {
                            Label(item.title, systemImage: item.icon)
                        }
                    }
                }
            }
            Section {
                Button {
                    ascending.toggle()
                } label: {
                    Label(ascending ? "升序（当前）" : "降序（当前）",
                          systemImage: ascending ? "arrow.up" : "arrow.down")
                }
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 34, height: 34)
        }
        .accessibilityLabel("排序")
    }
}

private struct QuickActionLabel: View {
    let title: String
    let systemImage: String
    let prominent: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
            Text(title).lineLimit(1)
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(prominent ? Color.white : Color.primary)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 11)
        .background {
            RoundedRectangle(cornerRadius: DS.innerCorner, style: .continuous)
                .fill(prominent ? AnyShapeStyle(DS.accent) : AnyShapeStyle(Material.ultraThinMaterial))
        }
        .overlay {
            RoundedRectangle(cornerRadius: DS.innerCorner, style: .continuous)
                .strokeBorder(.quaternary, lineWidth: 0.5)
        }
        .contentShape(Rectangle())
    }
}

private struct QuickActionButton: View {
    let title: String
    let systemImage: String
    let prominent: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            QuickActionLabel(title: title, systemImage: systemImage, prominent: prominent)
        }
        .buttonStyle(.plain)
    }
}

struct FolderRow: View {
    let folder: MediaFolder

    private var tint: Color {
        switch folder.source {
        case .own: return DS.accent
        case .authorized: return .blue
        case .vault: return .orange
        }
    }

    private var icon: String {
        switch folder.source {
        case .own: return "folder.fill"
        case .authorized: return "externaldrive.connected.to.line.below.fill"
        case .vault: return "lock.fill"
        }
    }

    /// 副标题：来源上级目录（子文件夹时） · 直属视频数量 · 大小
    private var subtitle: String {
        var parts: [String] = []
        if !folder.parentPath.isEmpty { parts.append(folder.parentPath) }
        if folder.videoCount > 0 {
            parts.append("\(folder.videoCount) 个视频")
            parts.append(folder.formattedSize)
        } else {
            parts.append("暂无视频")
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(tint.opacity(0.16))
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(tint)
            }
            .frame(width: 46, height: 46)

            VStack(alignment: .leading, spacing: 3) {
                Text(folder.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.ultraThinMaterial)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(.quaternary, lineWidth: 0.5)
        }
        .contentShape(Rectangle())
    }
}

/// 视频列表行：缩略图占位 + 名称 + 大小/日期 + 已观看进度。
/// 被 FolderBrowserView 与 VaultView 共用。
struct VideoRow: View {
    let item: VideoItem
    var showsChevron: Bool = true
    let action: () -> Void
    @EnvironmentObject private var progress: PlaybackProgressStore

    private var fraction: Double {
        min(1, max(0, progress.fraction(for: item.id)))
    }

    private var percentText: String {
        "已看 \(Int((fraction * 100).rounded()))%"
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                thumbnail
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.displayName)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        Text(item.formattedSize)
                        Text("·")
                        if fraction > 0.01 {
                            Text(percentText).foregroundStyle(DS.accent)
                        } else {
                            Text(item.createdAt, style: .date)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
                Spacer(minLength: 4)
                if showsChevron {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var thumbnail: some View {
        ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [DS.accent.opacity(0.22), DS.accent.opacity(0.08)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    )
                )
            Image(systemName: item.isEncrypted ? "lock.fill" : "play.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(DS.accent)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if fraction > 0.01 {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.28))
                        Capsule().fill(DS.accent)
                            .frame(width: max(3, geo.size.width * CGFloat(fraction)))
                    }
                }
                .frame(height: 3)
                .padding(.horizontal, 6)
                .padding(.bottom, 4)
            }
        }
        .frame(width: 64, height: 44)
    }
}

// MARK: - 排序工具

func sortedFolders(_ folders: [MediaFolder], field: MediaSortField, ascending: Bool) -> [MediaFolder] {
    folders.sorted { lhs, rhs in
        let result: ComparisonResult
        switch field {
        case .name:
            result = lhs.name.localizedStandardCompare(rhs.name)
        case .date:
            result = lhs.latestDate.compare(rhs.latestDate)
        case .size:
            if lhs.totalSize == rhs.totalSize {
                result = .orderedSame
            } else {
                result = lhs.totalSize < rhs.totalSize ? .orderedAscending : .orderedDescending
            }
        }
        if result == .orderedSame {
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        return ascending ? result == .orderedAscending : result == .orderedDescending
    }
}

func sortedVideos(_ videos: [VideoItem], field: MediaSortField, ascending: Bool) -> [VideoItem] {
    videos.sorted { lhs, rhs in
        let result: ComparisonResult
        switch field {
        case .name:
            result = lhs.name.localizedStandardCompare(rhs.name)
        case .date:
            result = lhs.createdAt.compare(rhs.createdAt)
        case .size:
            if lhs.size == rhs.size {
                result = .orderedSame
            } else {
                result = lhs.size < rhs.size ? .orderedAscending : .orderedDescending
            }
        }
        if result == .orderedSame {
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        return ascending ? result == .orderedAscending : result == .orderedDescending
    }
}
