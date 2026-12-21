import SwiftUI
import UniformTypeIdentifiers

/// 普通视频库：App 自带文件夹，可移入视频。
struct VideosView: View {
    @EnvironmentObject private var library: VideoLibrary
    @State private var showImporter = false
    @State private var playing: VideoItem?

    var body: some View {
        List {
            if library.plainVideos.isEmpty {
                ContentUnavailableView {
                    Label("还没有视频", systemImage: "film")
                } description: {
                    Text("点击下方「导入」把视频移入 App 自带文件夹，或在「文件」App 中拖入 VideoVault 文件夹。")
                } actions: {
                    Button("导入视频") { showImporter = true }
                }
            } else {
                ForEach(library.plainVideos) { item in
                    VideoRow(item: item) {
                        playing = item
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            library.delete(item)
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                    }
                    .swipeActions(edge: .leading) {
                        Button {
                            do { try library.moveToVault(item) }
                            catch { library.errorMessage = error.localizedDescription }
                        } label: {
                            Label("移入加密", systemImage: "lock")
                        }
                        .tint(.orange)
                    }
                }
            }
        }
        .navigationTitle("我的视频")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showImporter = true
                } label: {
                    Image(systemName: "plus")
                }
            }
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
        .alert("提示", isPresented: Binding(
            get: { library.errorMessage != nil },
            set: { if !$0 { library.errorMessage = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(library.errorMessage ?? "")
        }
        .fullScreenCover(item: $playing) { item in
            PlayerScreen(item: item) { playing = nil }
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
                    RoundedRectangle(cornerRadius: 8).fill(.quaternary)
                    Image(systemName: "play.rectangle.fill")
                        .foregroundStyle(.red)
                }
                .frame(width: 54, height: 40)

                VStack(alignment: .leading, spacing: 3) {
                    Text(item.displayName)
                        .font(.subheadline)
                        .lineLimit(1)
                    Text("\(item.formattedSize) · \(item.createdAt, style: .date)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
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
