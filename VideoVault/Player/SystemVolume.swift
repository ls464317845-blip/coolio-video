import Foundation
import MediaPlayer
import AVFoundation
import UIKit

/// iOS 没有公开的“设置系统媒体音量”API，业界通用做法是借助隐藏的 MPVolumeView 里的 slider。
final class SystemVolume {
    static let shared = SystemVolume()

    private let volumeView = MPVolumeView(frame: .zero)

    private init() {
        // 挂到窗口层级，确保内部 slider 被创建
        volumeView.showsRouteButton = false
        volumeView.isHidden = true
        if let window = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap({ $0.windows })
            .first(where: { $0.isKeyWindow }) {
            window.addSubview(volumeView)
        }
    }

    var current: Float {
        AVAudioSession.sharedInstance().outputVolume
    }

    func set(_ value: Float) {
        let clamped = min(1, max(0, value))
        guard let slider = volumeView.subviews.compactMap({ $0 as? UISlider }).first else { return }
        slider.value = clamped
        slider.sendActions(for: .valueChanged)
    }
}

/// 屏幕亮度（UIScreen.main.brightness 自 iOS 16 起被标记弃用，但仍可用）。
enum SystemBrightness {
    static var current: CGFloat { UIScreen.main.brightness }
    static func set(_ value: CGFloat) {
        UIScreen.main.brightness = min(1, max(0.05, value))
    }
}
