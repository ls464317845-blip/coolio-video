import Foundation
import SwiftUI

/// 播放器与安全偏好设置。手势默认生效，不再提供开关。
final class AppSettings: ObservableObject {
    @AppStorage("vv.unlockMethod") var unlockMethod: UnlockMethod = .faceID
    /// 播放中回到桌面 / 切到后台时自动进入画中画（返回按钮不会进入画中画）
    @AppStorage("vv.autoPiPInBackground") var autoPiPInBackground: Bool = true
    @AppStorage("vv.autoHideControls") var autoHideControls: Bool = true
    /// 竖屏时显示系统状态栏（开启后隐藏控制层时不再显示时间信息）
    @AppStorage("vv.showStatusBarInPortrait") var showStatusBarInPortrait: Bool = true
    /// 长按播放键的快播倍率
    @AppStorage("vv.longPressSpeed") var longPressSpeed: Double = 3.0
    @AppStorage("vv.defaultSpeed") var defaultSpeed: Double = 1.0
    @AppStorage("vv.rememberProgress") var rememberProgress: Bool = true
    @AppStorage("vv.loopPlayback") var loopPlayback: Bool = false
    /// 解码器偏好（播放页与设置页均可切换）
    @AppStorage("vv.decoderMode") var decoderMode: DecoderMode = .auto
    /// 外部字幕（SRT / VTT 叠加层）字号
    @AppStorage("vv.subtitleFontSize") var subtitleFontSize: Double = 18
}
