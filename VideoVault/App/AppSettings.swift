import Foundation
import SwiftUI

/// 播放器与安全偏好设置。手势默认生效，不再提供开关。
final class AppSettings: ObservableObject {
    @AppStorage("vv.unlockMethod") var unlockMethod: UnlockMethod = .faceID
    /// 播放中回到桌面 / 切到后台时自动进入画中画（返回按钮不会进入画中画）
    @AppStorage("vv.autoPiPInBackground") var autoPiPInBackground: Bool = true
    @AppStorage("vv.autoHideControls") var autoHideControls: Bool = true
    /// 控制层隐藏后，顶部仍显示精简进度条与系统状态栏（电池/时间）
    @AppStorage("vv.showMiniStatusBar") var showMiniStatusBar: Bool = true
    /// 长按播放键的快播倍率
    @AppStorage("vv.longPressSpeed") var longPressSpeed: Double = 3.0
    @AppStorage("vv.defaultSpeed") var defaultSpeed: Double = 1.0
    @AppStorage("vv.rememberProgress") var rememberProgress: Bool = true
    @AppStorage("vv.loopPlayback") var loopPlayback: Bool = false
}
