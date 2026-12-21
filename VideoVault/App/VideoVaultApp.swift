import SwiftUI

@main
struct VideoVaultApp: App {
    @StateObject private var theme = ThemeManager()
    @StateObject private var settings = AppSettings()
    @StateObject private var crypto = CryptoManager.shared
    @StateObject private var library = VideoLibrary.shared

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(theme)
                .environmentObject(settings)
                .environmentObject(crypto)
                .environmentObject(library)
                // 自适应浅色/深色：nil 表示跟随系统，手动模式时强制指定
                .preferredColorScheme(theme.preferredScheme)
        }
    }
}
