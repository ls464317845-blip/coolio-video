import SwiftUI
import UIKit

/// 支持按页面锁定屏幕方向：播放页切换横/竖屏时由 OrientationControl 更新掩码，
/// AppDelegate 返回当前掩码，旋转后不会被设备方向立刻改回去。
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        OrientationControl.currentMask
    }
}

@main
struct VideoVaultApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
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
