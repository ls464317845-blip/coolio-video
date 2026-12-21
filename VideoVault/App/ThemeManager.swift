import SwiftUI

/// 主题管理器：跟随系统 / 手动浅色 / 手动深色，并持久化到 UserDefaults。
/// 通过 `preferredColorScheme` 注入根视图，实现全 App 自适应切换。
final class ThemeManager: ObservableObject {
    @AppStorage("vv.themeMode") var mode: ThemeMode = .system {
        didSet { objectWillChange.send() }
    }

    /// 返回当前应使用的 colorScheme；nil 表示跟随系统。
    var preferredScheme: ColorScheme? {
        switch mode {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    /// 当前生效的配色（用于需要显式取值的场景）。
    func resolvedScheme(system: ColorScheme) -> ColorScheme {
        switch mode {
        case .system: return system
        case .light: return .light
        case .dark: return .dark
        }
    }
}
