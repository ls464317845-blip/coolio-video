import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var theme: ThemeManager
    @EnvironmentObject private var crypto: CryptoManager

    var body: some View {
        TabView {
            NavigationStack {
                VideosView()
            }
            .tabItem {
                Label("我的视频", systemImage: "film.stack")
            }

            NavigationStack {
                SettingsView()
            }
            .tabItem {
                Label("设置", systemImage: "gearshape")
            }
        }
        .tint(DS.accent)
        .onAppear { crypto.refresh() }
    }
}
