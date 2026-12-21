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
                Label("视频", systemImage: "film.stack")
            }

            NavigationStack {
                VaultView()
            }
            .tabItem {
                Label("加密", systemImage: "lock.shield")
            }

            NavigationStack {
                SettingsView()
            }
            .tabItem {
                Label("设置", systemImage: "gearshape")
            }
        }
        .tint(.red)
        .onAppear { crypto.refresh() }
    }
}
