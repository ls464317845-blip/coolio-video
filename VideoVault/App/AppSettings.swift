import Foundation
import SwiftUI

/// 播放器与安全偏好设置。手势默认生效，不再提供开关。
final class AppSettings: ObservableObject {
    @AppStorage("vv.unlockMethod") var unlockMethod: UnlockMethod = .faceID
    @AppStorage("vv.pipOnExit") var pipOnExit: Bool = true
    @AppStorage("vv.autoHideControls") var autoHideControls: Bool = true
    @AppStorage("vv.defaultSpeed") var defaultSpeed: Double = 1.0
    @AppStorage("vv.rememberProgress") var rememberProgress: Bool = true
    @AppStorage("vv.loopPlayback") var loopPlayback: Bool = false
}
