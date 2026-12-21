import SwiftUI
import UniformTypeIdentifiers

/// 我的视频：App 自带文件夹 + 授权文件夹，MX Player 风格分组，刷新、授权、私密入口。
struct VideosView: View {
    @EnvironmentObject private var library: VideoLibrary
    @EnvironmentObject private var crypto: CryptoManager

    @State private var showImporter = false
    @State private var showFolderPicker = false
    @State private var showPrivate = false
    @State private var playing: VideoItem?
    @State private var pendingPrivateMove: VideoItem?
    @State private var toast: String?

    private var showToast: Binding<Bool> {
        Binding(get: { toast != nil }, set: { if !$0 { toast = nil } })
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                headerSection
                folderSection
                videoSection
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .background {
            LinearGradient(
                colors: [.accentColor.opacity(0.06), .clear],
                startPoint: .top, endPoint: .center
            ).ignoresSafeArea()
        }
        .navigationTitle("我的视频")
        .toolbar { toolbar }
        .onAppear { library.prepareAndScan() }
        .sheet(isPresented: $showPrivate) {
            NavigationStack { VaultView() }
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.movie, .video],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls): Task { await library.importVideos(from: urls, toVault: false) }
            case .failure(let error): library.errorMessage = error.localizedDescription
            }
        }
        .fileImporter(
            isPresented: $showFolderPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { library.authorizeFolder(url) }
            case .failure(let error):
                library.errorMessage = error.localizedDescription
            }
        }
        .alert("提示", isPresented: showToast) { Button("好", role: .cancel) {} } message: { Text(toast ?? "") }
        .alert("提示", isPresented: Binding(
            get: { library.errorMessage != nil },
            set: { if !$0 { library.errorMessage = nil } }
        )) { Button("好", role: .cancel) {} } message: { Text(library.errorMessage ?? "") }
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
    }

    // MARK: - 顶部

    private var headerSection: some View {
        GlassCard {
            HStack(spacing: 14) {
                ZStack {
                    Circle().fill(DS.accent.opacity(0.15))
                    Image(systemName: "film.stack.fill")
                        .font(.title2)
                        .foregroundStyle(DS.accent)
                }
                .frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text("本地影片库").font(.headline)
                    Text("\(library.plainVideos.count) 个视频 · \(library.authorizedFolders.count) 个授权文件夹")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                GlassCircleButton(systemImage: "arrow.clockwise", tint: DS.accent) {
                    library.refresh()
                    toast = "已刷新文件夹"
                }
            }
        }
    }

    // MARK: - 文件夹区

    private var folderSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader("文件夹", systemImage: "folder.fill")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    // 私密文件夹入口（需求 8）
                    Button { showPrivate = true } label: {
                        FolderTile(
                            title: "私密文件夹",
                            count: library.vaultVideos.count,
                            systemImage: "lock.shield.fill",
                            tint: .orange
                        )
                    }
                    .buttonStyle(.plain)

                    // App 自带文件夹
                    FolderTile(
                        title: "我的视频",
                        count: library.plainVideos.filter { if case .own = $0.source { return true } else { return false } }.count,
                        systemImage: "folder.fill",
                        tint: DS.accent
                    )

                    // 已授权文件夹
                    ForEach(library.authorizedFolders) { folder in
                        FolderTile(
                            title: folder.name,
                            count: library.plainVideos.filter { if case .authorized(let id) = $0.source { return id == folder.id } else { return false } }.count,
                            systemImage: "externaldrive.connected.to.line.below.fill",
                            tint: .blue
                        )
                    }

                    // 添加授权文件夹
                    Button { showFolderPicker = true } label: {
                        VStack(spacing: 8) {
                            ZStack {
                                Circle().fill(.ultraThinMaterial)
                                Image(systemName: "plus").font(.title3.weight(.semibold))
                            }
                            .frame(width: 42, height: 42)
                            Text("添加文件夹").font(.caption2).foregroundStyle(.secondary)
                        }
                        .frame(width: 92)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.vertical, 2)
            }
        }
    }

    // MARK: - 视频列表（MX Player 风格分组）

    private var videoSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader("全部视频", systemImage: "video.fill")
            if library.plainVideos.isEmpty {
                GlassCard {
                    VStack(spacing: 12) {
                        Image(systemName: "film").font(.system(size: 40)).foregroundStyle(.secondary)
                        Text("还没有视频").font(.headline)
                        Text("点击右上角「导入」添加视频，或「添加文件夹」授权一个文件夹后自动扫描。")
                            .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
                }
            } else {
                ForEach(library.groupedVideos(library.plainVideos)) { group in
                    GlassCard(padding: 10) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Image(systemName: groupIcon(group.source)).foregroundStyle(groupTint(group.source))
                                Text(group.name).font(.subheadline.weight(.semibold))
                                GlassBadge("\(group.items.count)", systemImage: "number")
                                Spacer()
                            }
                            ForEach(group.items) { item in
                                VideoRow(item: item) { playing = item }
                                    .contextMenu {
                                        Button { moveToPrivate(item) } label: {
                                            Label("移入私密文件夹", systemImage: "lock")
                                        }
                                        Button(role: .destructive) { library.delete(item) } label: {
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

    private func moveToPrivate(_ item: VideoItem) {
        guard crypto.isConfigured else {
            toast = "请先在「设置」中开启私密文件夹"
            return
        }
        if crypto.isUnlocked {
            do { try library.moveToVault(item); toast = "已移入私密文件夹" }
            catch { toast = error.localizedDescription }
        } else {
            pendingPrivateMove = item
        }
    }

    // MARK: - 工具栏

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            GlassCircleButton(systemImage: "folder.badge.plus") { showFolderPicker = true }
        }
        ToolbarItem(placement: .topBarTrailing) {
            GlassCircleButton(systemImage: "plus", tint: DS.accent) { showImporter = true }
        }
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
}

// MARK: - 组件

private struct SectionHeader: View {
    let title: String
    let systemImage: String
    init(_ title: String, systemImage: String) {
        self.title = title; self.systemImage = systemImage
    }
    var body: some View {
        Label(title, systemImage: systemImage)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.leading, 4)
    }
}

struct FolderTile: View {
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
                .font(.caption2).foregroundStyle(.secondary)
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

struct VideoRow: View {
    let item: VideoItem
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9).fill(DS.accent.opacity(0.12))
                    Image(systemName: "play.rectangle.fill").foregroundStyle(DS.accent)
                }
                .frame(width: 52, height: 40)

                VStack(alignment: .leading, spacing: 3) {
                    Text(item.displayName).font(.subheadline).lineLimit(1)
                    Text("\(item.formattedSize) · \(item.createdAt, style: .date)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if item.isEncrypted {
                    Image(systemName: "lock.fill").foregroundStyle(.orange)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
