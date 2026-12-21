import Foundation
import SwiftUI

/// 播放器与安全的用户偏好设置，全部持久化。
final class AppSettings: ObservableObject {
    @AppStorage("vv.unlockMethod") var unlockMethod: UnlockMethod = .faceID
    @AppStorage("vv.pipOnExit") var pipOnExit: Bool = true
    @AppStorage("vv.brightnessGesture") var brightnessGesture: Bool = true
    @AppStorage("vv.volumeGesture") var volumeGesture: Bool = true
    @AppStorage("vv.seekGesture") var seekGesture: Bool = true
    @AppStorage("vv.autoHideControls") var autoHideControls: Bool = true
    @AppStorage("vv.doubleTapPlayPause") var doubleTapPlayPause: Bool = true
    @AppStorage("vv.defaultSpeed") var defaultSpeed: Double = 1.0
    @AppStorage("vv.rememberProgress") var rememberProgress: Bool = true
    @AppStorage("vv.loopPlayback") var loopPlayback: Bool = false
    @AppStorage("vv.brightnessSensitivity") var brightnessSensitivity: Double = 1.0
    @AppStorage("vv.volumeSensitivity") var volumeSensitivity: Double = 1.0
    @AppStorage("vv.seekSensitivity") var seekSensitivity: Double = 1.0
}
