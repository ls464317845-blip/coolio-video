import Foundation
import AVFoundation
import UIKit

/// 画面控制：旋转角度、填充模式、缩放、双指平移偏移，按视频（稳定 ID）持久化。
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
            case .aspectFill: return "裁剪填充"
            case .stretch: return "拉伸"
            }
        }

        var shortTitle: String {
            switch self {
            case .aspect: return "自适应"
            case .aspectFill: return "裁剪"
            case .stretch: return "拉伸"
            }
        }

        var icon: String {
            switch self {
            case .aspect: return "rectangle.dashed"
            case .aspectFill: return "rectangle.fill"
            case .stretch: return "arrow.left.and.right"
            }
        }

        var gravity: AVLayerVideoGravity {
            switch self {
            case .aspect: return .resizeAspect
            case .aspectFill: return .resizeAspectFill
            case .stretch: return .resize
            }
        }

        /// 播放页按钮点击时按 自适应 → 裁剪填充 → 拉伸 循环切换。
        var next: FillMode {
            switch self {
            case .aspect: return .aspectFill
            case .aspectFill: return .stretch
            case .stretch: return .aspect
            }
        }
    }

    // MARK: 状态

    struct State: Codable, Equatable {
        var rotation: Int = 0                       // 0/90/180/270
        var fillMode: String = FillMode.aspect.rawValue
        var zoom: CGFloat = 1.0                     // 双指缩放 0.5x ~ 5x
        var offsetX: CGFloat = 0                    // 双指移动后的画布偏移
        var offsetY: CGFloat = 0

        init() {}

        private enum CodingKeys: String, CodingKey {
            case rotation, fillMode, zoom, offsetX, offsetY
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            rotation = try container.decodeIfPresent(Int.self, forKey: .rotation) ?? 0
            fillMode = try container.decodeIfPresent(String.self, forKey: .fillMode) ?? FillMode.aspect.rawValue
            zoom = try container.decodeIfPresent(CGFloat.self, forKey: .zoom) ?? 1.0
            offsetX = try container.decodeIfPresent(CGFloat.self, forKey: .offsetX) ?? 0
            offsetY = try container.decodeIfPresent(CGFloat.self, forKey: .offsetY) ?? 0
        }

        var fill: FillMode {
            get { FillMode(rawValue: fillMode) ?? .aspect }
            set { fillMode = newValue.rawValue }
        }
    }

    // MARK: 持久化

    static func key(for id: String) -> String { "vv.transform.v2.\(id)" }

    static func load(for id: String) -> State {
        guard let data = UserDefaults.standard.data(forKey: key(for: id)),
              let state = try? JSONDecoder().decode(State.self, from: data) else { return State() }
        return state
    }

    static func save(_ state: State, for id: String) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        UserDefaults.standard.set(data, forKey: key(for: id))
    }

    // MARK: 应用到 AVPlayerLayer

    /// 把旋转 / 填充模式 / 缩放 / 平移一次性应用到 layer。
    /// - 90°/270° 时交换 layer bounds，让「自适应 / 裁剪」按旋转后的画面尺寸计算，画面不会突然变小；
    /// - 旋转/缩放围绕中心，offset 在屏幕坐标系里平移整幅画面。
    static func apply(_ state: State, to layer: AVPlayerLayer, in bounds: CGRect) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let fill = state.fill
        layer.videoGravity = fill.gravity

        let normalized = ((state.rotation % 360) + 360) % 360
        let swapped = normalized == 90 || normalized == 270
        let targetSize = swapped
            ? CGSize(width: bounds.height, height: bounds.width)
            : bounds.size

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if layer.bounds.size != targetSize {
            layer.bounds = CGRect(origin: .zero, size: targetSize)
        }
        layer.position = CGPoint(x: bounds.midX, y: bounds.midY)

        var transform = CGAffineTransform(translationX: state.offsetX, y: state.offsetY)
        if normalized != 0 {
            transform = transform.rotated(by: CGFloat(normalized) * .pi / 180)
        }
        if state.zoom != 1 {
            transform = transform.scaledBy(x: state.zoom, y: state.zoom)
        }
        layer.setAffineTransform(transform)
        CATransaction.commit()
    }
}

/// 屏幕方向控制（公开 API：UIWindowScene.requestGeometryUpdate，iOS 16+）。
enum OrientationControl {
    static func lock(_ orientation: UIInterfaceOrientation) {
        DispatchQueue.main.async {
            guard let scene = activeScene() else { return }
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask(for: orientation)))
        }
    }

    static func unlockAll() {
        DispatchQueue.main.async {
            guard let scene = activeScene() else { return }
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .all))
        }
    }

    static func isLandscape() -> Bool {
        guard let scene = activeScene() else { return false }
        let o = scene.interfaceOrientation
        return o == .landscapeLeft || o == .landscapeRight
    }

    private static func activeScene() -> UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
    }

    private static func mask(for orientation: UIInterfaceOrientation) -> UIInterfaceOrientationMask {
        switch orientation {
        case .portrait: return .portrait
        case .portraitUpsideDown: return .portraitUpsideDown
        case .landscapeLeft: return .landscapeLeft
        case .landscapeRight: return .landscapeRight
        default: return .all
        }
    }
}

/// 屏幕常亮控制（公开 API：UIApplication.shared.isIdleTimerDisabled）。
enum IdleTimer {
    static func setEnabled(_ enabled: Bool) {
        DispatchQueue.main.async {
            UIApplication.shared.isIdleTimerDisabled = enabled
        }
    }
}
