import SwiftUI

@main
struct VideoVaultApp: App {
    @StateObject private var theme = ThemeManager()
    @StateObject private var settings = AppSettings()
    @StateObject private var crypto = CryptoManager.shared
    @StateObject private var library = VideoLibrary.shared
    @StateObject private var progress = PlaybackProgressStore.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(theme)
                .environmentObject(settings)
                .environmentObject(crypto)
                .environmentObject(library)
                .environmentObject(progress)
                // 自适应浅色/深色：nil 表示跟随系统，手动模式时强制指定
                .preferredColorScheme(theme.preferredScheme)
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        // 回到前台时后台静默扫描，新文件自动出现，不打断当前列表
                        library.refresh()
                    }
                }
        }
    }
}
