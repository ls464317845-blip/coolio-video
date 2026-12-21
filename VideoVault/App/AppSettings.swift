import Foundation
import SwiftUI

/// 播放器与安全偏好设置。手势默认生效，不再提供开关。
final class AppSettings: ObservableObject {
    @AppStorage("vv.unlockMethod") var unlockMethod: UnlockMethod = .faceID
    /// 播放中回到桌面 / 切到后台时自动进入画中画（返回按钮不会进入画中画）
    @AppStorage("vv.autoPiPInBackground") var autoPiPInBackground: Bool = true
    @AppStorage("vv.autoHideControls") var autoHideControls: Bool = true
    @AppStorage("vv.defaultSpeed") var defaultSpeed: Double = 1.0
    @AppStorage("vv.rememberProgress") var rememberProgress: Bool = true
    @AppStorage("vv.loopPlayback") var loopPlayback: Bool = false
}
