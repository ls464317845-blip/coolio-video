import SwiftUI

/// 单页结构：不再使用 TabView，只保留「我的视频」首页，
/// 设置入口位于右上角齿轮按钮，点击后 push 到设置页。
struct ContentView: View {
    @EnvironmentObject private var crypto: CryptoManager

    var body: some View {
        NavigationStack {
            VideosView()
        }
        .tint(DS.accent)
        .onAppear { crypto.refresh() }
    }
}
