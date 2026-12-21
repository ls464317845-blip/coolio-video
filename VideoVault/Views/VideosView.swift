import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 我的视频：App 自带文件夹 + 授权文件夹。
/// 布局参考 VLC / Infuse / MX Player 等成熟开源播放器：
/// 顶部概览卡片（导入/添加文件夹）→ 继续观看 → 文件夹横条 → 按文件夹分组的视频列表。
/// 每次进入页面都会在后台静默扫描刷新，列表按稳定 ID 做差异更新，全程无感。
struct VideosView: View {
    @EnvironmentObject private var library: VideoLibrary
    @EnvironmentObject private var crypto: CryptoManager
    @EnvironmentObject private var progress: PlaybackProgressStore

    @State private var showImporter = false
    @State private var showFolderPicker = false
    @State private var showPrivate = false
    @State private var playing: VideoItem?
    @State private var pendingPrivateMove: VideoItem?
    @State private var toast: String?
    @State private var logoPressCount = 0

    // MARK: - 计算属性

    private var ownCount: Int {
        library.plainVideos.filter { item in
            if case .own = item.source { return true } else { return false }
        }.count
    }

    private var continueItems: [VideoItem] {
        let watched = library.plainVideos.filter { progress.fraction(for: $0.id) > 0.01 }
        let sorted = watched.sorted { lhs, rhs in
            let l = progress.record(for: lhs.id)?.updatedAt ?? .distantPast
            let r = progress.record(for: rhs.id)?.updatedAt ?? .distantPast
            return l > r
        }
        return Array(sorted.prefix(10))
    }

    private var toastBinding: Binding<Bool> {
        Binding(get: { toast != nil }, set: { if !$0 { toast = nil } })
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { library.errorMessage != nil }, set: { if !$0 { library.errorMessage = nil } })
    }

    // MARK: - Body

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                overviewCard
                if !continueItems.isEmpty {
                    continueSection
                }
                folderSection
                videoSection
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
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
        .navigationTitle("我的视频")
        .navigationBarTitleDisplayMode(.large)
        .toolbar { toolbar }
        .onAppear {
            // 每次进入都触发后台静默扫描：不显示加载态、不阻塞、不重排已有列表
            library.prepareAndScan()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            library.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: .pipRestoreRequested)) { note in
            if let item = note.object as? VideoItem {
                playing = item
            }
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
            FolderPicker { url in
                library.authorizeFolder(url)
                showFolderPicker = false
            }
            .ignoresSafeArea()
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
        .alert("提示", isPresented: errorBinding) {
            Button("好", role: .cancel) {}
        } message: {
            Text(library.errorMessage ?? "")
        }
    }

    // MARK: - 顶部概览

    private var overviewCard: some View {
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
                        Text("XSPlayer 本地媒体库").font(.headline)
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

    // MARK: - 继续观看

    private var continueSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader("继续观看", systemImage: "play.circle.fill")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(continueItems) { item in
                        ContinueWatchingCard(item: item) { playing = item }
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    // MARK: - 文件夹

    private var folderSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader("文件夹", systemImage: "folder.fill")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    FolderTile(
                        title: "我的视频",
                        count: ownCount,
                        systemImage: "folder.fill",
                        tint: DS.accent
                    )
                    ForEach(library.authorizedFolders) { folder in
                        FolderTile(
                            title: folder.name,
                            count: authorizedCount(folder.id),
                            systemImage: "externaldrive.connected.to.line.below.fill",
                            tint: .blue
                        )
                        .contextMenu {
                            Button(role: .destructive) {
                                library.removeAuthorizedFolder(folder)
                            } label: {
                                Label("移除授权文件夹", systemImage: "minus.circle")
                            }
                        }
                    }
                    Button { showFolderPicker = true } label: {
                        VStack(spacing: 8) {
                            ZStack {
                                Circle().fill(.ultraThinMaterial)
                                Image(systemName: "plus").font(.title3.weight(.semibold))
                            }
                            .frame(width: 44, height: 44)
                            Text("添加文件夹").font(.caption2).foregroundStyle(.secondary)
                        }
                        .frame(width: 96)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.vertical, 2)
            }
        }
    }

    // MARK: - 视频列表（按文件夹分组）

    private var videoSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader("全部视频", systemImage: "video.fill")
            if library.plainVideos.isEmpty {
                emptyCard
            } else {
                ForEach(library.groupedVideos(library.plainVideos)) { group in
                    GlassCard(cornerRadius: DS.corner, padding: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 8) {
                                Image(systemName: groupIcon(group.source))
                                    .foregroundStyle(groupTint(group.source))
                                Text(group.name)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                Spacer(minLength: 6)
                                Text("\(group.items.count) 个")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 4)
                            .padding(.bottom, 6)

                            ForEach(group.items) { item in
                                VideoRow(item: item) { playing = item }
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
                    }
                }
            }
        }
    }

    private var emptyCard: some View {
        GlassCard {
            VStack(spacing: 12) {
                Image(systemName: "film").font(.system(size: 40)).foregroundStyle(.secondary)
                Text("还没有视频").font(.headline)
                Text("点上方「导入视频」把视频放进 XSPlayer 文件夹，或「添加文件夹」授权一个文件夹后自动扫描。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)
        }
    }

    // MARK: - 工具栏（右上角设置按钮）

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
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

    // MARK: - 辅助

    private func authorizedCount(_ folderID: UUID) -> Int {
        library.plainVideos.filter { item in
            if case .authorized(let id) = item.source { return id == folderID } else { return false }
        }.count
    }

    private func groupIcon(_ source: VideoSource) -> String {
        switch source {
        case .own: return "folder.fill"
        case .authorized: return "externaldrive.connected.to.line.below.fill"
        case .vault: return "lock.fill"
        }
    }

    private func groupTint(_ source: VideoSource) -> Color {
        switch source {
        case .own: return DS.accent
        case .authorized: return .blue
        case .vault: return .orange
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

private struct SectionHeader: View {
    let title: String
    let systemImage: String

    init(_ title: String, systemImage: String) {
        self.title = title
        self.systemImage = systemImage
    }

    var body: some View {
        Label(title, systemImage: systemImage)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.leading, 4)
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

private struct FolderTile: View {
    let title: String
    let count: Int
    let systemImage: String
    let tint: Color

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                Circle().fill(tint.opacity(0.16))
                Image(systemName: systemImage).font(.title3).foregroundStyle(tint)
            }
            .frame(width: 44, height: 44)
            Text(title)
                .font(.caption.weight(.medium))
                .lineLimit(1)
            Text("\(count) 个")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(width: 96)
        .padding(.vertical, 12)
        .background {
            RoundedRectangle(cornerRadius: DS.innerCorner, style: .continuous)
                .fill(.ultraThinMaterial)
        }
        .overlay {
            RoundedRectangle(cornerRadius: DS.innerCorner, style: .continuous)
                .strokeBorder(.quaternary, lineWidth: 0.5)
        }
    }
}

private struct ContinueWatchingCard: View {
    let item: VideoItem
    let action: () -> Void
    @EnvironmentObject private var progress: PlaybackProgressStore

    private var fraction: Double {
        min(1, max(0, progress.fraction(for: item.id)))
    }

    private var remainingText: String {
        guard let rec = progress.record(for: item.id) else { return "" }
        return "剩余 " + formatClock(max(0, rec.duration - rec.time))
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                ZStack(alignment: .bottomLeading) {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [DS.accent.opacity(0.38), Color.black.opacity(0.6)],
                                startPoint: .topLeading, endPoint: .bottomTrailing
                            )
                        )
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(.white.opacity(0.92))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.28))
                            Capsule().fill(DS.accent)
                                .frame(width: max(4, geo.size.width * CGFloat(fraction)))
                        }
                    }
                    .frame(height: 4)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
                }
                .frame(width: 156, height: 92)

                Text(item.displayName)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(remainingText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(width: 156, alignment: .leading)
            .padding(10)
            .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.ultraThinMaterial)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.quaternary, lineWidth: 0.5)
            }
        }
        .buttonStyle(.plain)
    }
}

/// 视频列表行：缩略图占位 + 名称 + 大小/日期 + 已观看进度。
/// 被 VideosView 与 VaultView 共用。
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
