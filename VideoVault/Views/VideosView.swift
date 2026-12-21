import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 我的视频：MX Player 风格的单列表文件夹浏览器。
/// - 顶部概览卡（本地媒体库 + 导入视频 / 添加授权文件夹）
/// - 文件夹列表：递归加载所有「含视频」的子文件夹并平铺显示（不再逐层点进去），可排序
/// - 点进文件夹直接看到该文件夹（含子目录）里的全部视频
/// - 右下角「继续播放」悬浮按钮：从最近的播放记录继续
/// - 每次进入页面都会在后台静默递归扫描刷新，内容不变不重绘、不闪烁
struct VideosView: View {
    @EnvironmentObject private var library: VideoLibrary
    @EnvironmentObject private var crypto: CryptoManager
    @EnvironmentObject private var progress: PlaybackProgressStore

    @AppStorage("vv.sort.field") private var sortFieldRaw = MediaSortField.name.rawValue
    @AppStorage("vv.sort.ascending") private var sortAscending = true

    @State private var showImporter = false
    @State private var showFolderPicker = false
    @State private var showPrivate = false
    @State private var playing: VideoItem?
    @State private var toast: String?
    @State private var logoPressCount = 0

    private var sortField: MediaSortField {
        MediaSortField(rawValue: sortFieldRaw) ?? .name
    }

    /// 所有含视频的文件夹（平铺，跨来源）
    private var sortedAllFolders: [MediaFolder] {
        sortedFolders(library.allVideoFolders(), field: sortField, ascending: sortAscending)
    }

    /// 最近一次未看完的播放记录（fraction 0.01~0.99）
    private var continueItem: VideoItem? {
        let candidates = progress.records
            .filter { $0.value.fraction > 0.01 && $0.value.fraction < 0.995 }
            .sorted { $0.value.updatedAt > $1.value.updatedAt }
        for (id, _) in candidates {
            if let item = library.plainVideos.first(where: { $0.id == id }) ?? library.vaultVideos.first(where: { $0.id == id }) {
                return item
            }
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
                    if library.plainVideos.isEmpty {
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
        .sheet(isPresented: $showPrivate) {
            NavigationStack { VaultView() }
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.movie, .video],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                Task { await library.importVideos(from: urls, toVault: false) }
            case .failure(let error):
                library.errorMessage = error.localizedDescription
            }
        }
        .sheet(isPresented: $showFolderPicker) {
            FolderPicker(onPick: { url in
                library.authorizeFolder(url)
                showFolderPicker = false
            }, onReject: { message in
                library.errorMessage = message
                showFolderPicker = false
            }, onDismiss: {
                showFolderPicker = false
            })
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
                    QuickActionButton(title: "添加文件夹", systemImage: "folder.badge.plus", prominent: false) {
                        showFolderPicker = true
                    }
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
                Text("点上方「导入视频」把视频放进 XSPlayer 文件夹，或「添加文件夹」授权一个文件夹后自动递归扫描。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
        }
        .padding(.top, 6)
    }

    // MARK: - 工具栏（排序 + 右上角设置）

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            SortMenu()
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

// MARK: - 文件夹内视频列表（含所有子目录，不再逐层点击）

struct FolderBrowserView: View {
    let route: FolderRoute

    @EnvironmentObject private var library: VideoLibrary
    @EnvironmentObject private var crypto: CryptoManager

    @AppStorage("vv.sort.field") private var sortFieldRaw = MediaSortField.name.rawValue
    @AppStorage("vv.sort.ascending") private var sortAscending = true

    @State private var playing: VideoItem?
    @State private var pendingPrivateMove: VideoItem?
    @State private var toast: String?

    private var sortField: MediaSortField {
        MediaSortField(rawValue: sortFieldRaw) ?? .name
    }

    private var toastBinding: Binding<Bool> {
        Binding(get: { toast != nil }, set: { if !$0 { toast = nil } })
    }

    private var videos: [VideoItem] {
        sortedVideos(library.videosInFolder(source: route.source, path: route.path), field: sortField, ascending: sortAscending)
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
                        Text("\(videos.count) 个视频")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Label("按\(sortField.title)\(sortAscending ? "升序" : "降序")",
                              systemImage: sortAscending ? "arrow.up" : "arrow.down")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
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
            .padding(.bottom, 36)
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
        }
        .fullScreenCover(item: $playing) { item in
            PlayerScreen(item: item) { playing = nil }
        }
        .sheet(item: $pendingPrivateMove) { item in
            MoveToPrivateSheet(item: item) { moved in
                if moved { toast = "已移入私密文件夹" }
                pendingPrivateMove = nil
            }
            .presentationDetents([.medium])
        }
        .alert("提示", isPresented: toastBinding) {
            Button("好", role: .cancel) {}
        } message: {
            Text(toast ?? "")
        }
    }

    private var emptyCard: some View {
        GlassCard(cornerRadius: DS.corner, padding: 14) {
            VStack(spacing: 10) {
                Image(systemName: "folder").font(.system(size: 36)).foregroundStyle(.secondary)
                Text("此文件夹为空").font(.headline)
                Text("可以在「我的视频」首页导入视频，或把视频移入当前文件夹后回来查看。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
        }
        .padding(.top, 10)
    }

    private func videoRow(_ item: VideoItem) -> some View {
        VideoRow(item: item) { play(item) }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(.ultraThinMaterial)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(.quaternary, lineWidth: 0.5)
            }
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

    private func moveToPrivate(_ item: VideoItem) {
        guard crypto.isConfigured else {
            toast = "请先在「设置 → 私密文件夹」中开启"
            return
        }
        if crypto.isUnlocked {
            do {
                try library.moveToVault(item)
                toast = "已移入私密文件夹"
            } catch {
                toast = error.localizedDescription
            }
        } else {
            pendingPrivateMove = item
        }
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

private struct QuickActionButton: View {
    let title: String
    let systemImage: String
    let prominent: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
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
                Text("\(folder.videoCount) 个视频 · \(folder.formattedSize)")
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
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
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
