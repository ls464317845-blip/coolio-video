import SwiftUI

/// 选集面板：列出当前播放视频所在文件夹下的所有视频。
struct EpisodeSheet: View {
    let current: VideoItem
    let episodes: [VideoItem]
    let onSelect: (VideoItem) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(episodes) { item in
                        Button {
                            onSelect(item)
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 8)
                                        .fill(item.id == current.id ? AnyShapeStyle(DS.accent.opacity(0.2)) : AnyShapeStyle(.quaternary))
                                    Image(systemName: item.id == current.id ? "play.circle.fill" : "play.rectangle")
                                        .foregroundStyle(item.id == current.id ? DS.accent : .secondary)
                                }
                                .frame(width: 44, height: 34)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.displayName)
                                        .font(.subheadline)
                                        .lineLimit(1)
                                        .foregroundStyle(item.id == current.id ? DS.accent : .primary)
                                    Text(item.formattedSize)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("共 \(episodes.count) 集 · 当前文件夹")
                }
            }
            .navigationTitle("选集")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
