import Foundation
import AVFoundation
import UIKit

/// 画面控制：旋转角度、填充模式、双指平移偏移，按视频持久化。
enum PlayerTransform {
    // MARK: 画面填充模式
    enum FillMode: String, CaseIterable, Identifiable {
        case aspect      // 自适应（完整显示，可能留黑边）
        case aspectFill  // 裁剪填充
        case stretch     // 拉伸

        var id: String { rawValue }
        var title: String {
            switch self {
            case .aspect: return "自适应"
            case .aspectFill: return "裁剪"
            case .stretch: return "拉伸"
            }
        }
        var gravity: AVLayerVideoGravity {
            switch self {
            case .aspect: return .resizeAspect
            case .aspectFill: return .resizeAspectFill
            case .stretch: return .resize
            }
        }
    }

    struct State: Codable {
        var rotation: Int = 0              // 0/90/180/270
        var fillMode: String = FillMode.aspect.rawValue
        var offsetX: CGFloat = 0
        var offsetY: CGFloat = 0
    }

    static func key(for id: UUID) -> String { "vv.transform.\(id.uuidString)" }

    static func load(for id: UUID) -> State {
        guard let data = UserDefaults.standard.data(forKey: key(for: id)),
              let state = try? JSONDecoder().decode(State.self, from: data) else { return State() }
        return state
    }

    static func save(_ state: State, for id: UUID) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        UserDefaults.standard.set(data, forKey: key(for: id))
    }

    /// 把画面状态应用到 layer（iOS 16+ 用 videoRotationAngle 做真实旋转）。
    static func apply(_ state: State, to layer: AVPlayerLayer) {
        layer.videoGravity = FillMode(rawValue: state.fillMode)?.gravity ?? .resizeAspect
        if #available(iOS 16.0, *) {
            layer.videoRotationAngle = Double(state.rotation)
        }
        // 平移用 transform（旋转后仍以画面中心为基准）
        let angle = CGFloat(state.rotation) * .pi / 180
        var t = CGAffineTransform(translationX: state.offsetX, y: state.offsetY)
        t = t.rotated(by: angle)
        layer.setAffineTransform(t)
    }
}

/// 屏幕方向控制（公开 API：UIWindowScene.requestGeometryUpdate，iOS 16+）。
enum OrientationControl {
    static func lock(_ orientation: UIInterfaceOrientation) {
        guard #available(iOS 16.0, *),
              let scene = UIApplication.shared.connectedScenes
                  .compactMap({ $0 as? UIWindowScene })
                  .first(where: { $0.activationState == .foregroundActive }) else { return }
        let mask: UIInterfaceOrientationMask
        switch orientation {
        case .portrait: mask = .portrait
        case .portraitUpsideDown: mask = .portraitUpsideDown
        case .landscapeLeft: mask = .landscapeLeft
        case .landscapeRight: mask = .landscapeRight
        default: mask = .all
        }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask))
    }

    static func unlockAll() {
        guard #available(iOS 16.0, *),
              let scene = UIApplication.shared.connectedScenes
                  .compactMap({ $0 as? UIWindowScene })
                  .first(where: { $0.activationState == .foregroundActive }) else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: .all))
    }
}

/// 屏幕常亮控制
enum IdleTimer {
    static func setEnabled(_ enabled: Bool) {
        UIApplication.shared.isIdleTimerDisabled = enabled
    }
}
