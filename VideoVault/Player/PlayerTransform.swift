import Foundation
import AVFoundation
import UIKit

/// 画面控制：填充模式、双指缩放、双指平移偏移，按视频（稳定 ID）持久化。
/// 注意：播放页不提供「旋转画面」，只保留横屏 / 竖屏切换；缩放与平移从画中画返回后保持不变。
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
        var fillMode: String = FillMode.aspect.rawValue
        var zoom: CGFloat = 1.0                     // 双指缩放 0.5x ~ 5x
        var offsetX: CGFloat = 0                    // 双指移动后的画布偏移
        var offsetY: CGFloat = 0

        init() {}

        private enum CodingKeys: String, CodingKey {
            case fillMode, zoom, offsetX, offsetY
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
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

    static func key(for id: String) -> String { "vv.transform.v3.\(id)" }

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

    /// 裁剪模式下允许平移的范围（超出屏幕的半宽/半高）。
    /// 裁剪的大小由视频比例与屏幕比例决定：先按 resizeAspect 适配屏幕，再按 cover 放大到铺满屏幕；
    /// 双指平移限制在这个范围内，画面始终铺满屏幕，不会拖出黑边，字幕可以通过上/下拖动画面显示出来。
    /// 非裁剪模式返回无限大，保持原有的自由平移行为。
    static func panLimits(state: State, bounds: CGSize, naturalSize: CGSize) -> (x: CGFloat, y: CGFloat) {
        guard state.fill == .aspectFill,
              bounds.width > 0, bounds.height > 0,
              naturalSize.width > 0, naturalSize.height > 0 else {
            return (x: .greatestFiniteMagnitude, y: .greatestFiniteMagnitude)
        }
        let fitScale = min(bounds.width / naturalSize.width, bounds.height / naturalSize.height)
        let fittedW = naturalSize.width * fitScale
        let fittedH = naturalSize.height * fitScale
        let cover = max(bounds.width / fittedW, bounds.height / fittedH)
        let total = cover * max(state.zoom, 1)
        return (
            x: max(0, (fittedW * total - bounds.width) / 2),
            y: max(0, (fittedH * total - bounds.height) / 2)
        )
    }

    /// 把填充模式 / 缩放 / 平移一次性应用到 layer（围绕中心缩放，偏移在屏幕坐标系平移整幅画面）。
    /// 裁剪模式不再直接让 AVPlayerLayer 裁剪（那样会把字幕裁掉且拖动露黑底），
    /// 而是用 resizeAspect + cover 缩放实现「可拖动的裁剪」，配合 panLimits 保证不露黑边。
    static func apply(_ state: State, to layer: AVPlayerLayer, in bounds: CGRect, naturalSize: CGSize = .zero) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let cropEnabled = state.fill == .aspectFill && naturalSize.width > 0 && naturalSize.height > 0
        layer.videoGravity = cropEnabled ? .resizeAspect : state.fill.gravity

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let targetBounds = CGRect(origin: .zero, size: bounds.size)
        if layer.bounds != targetBounds {
            layer.bounds = targetBounds
        }
        layer.position = CGPoint(x: bounds.midX, y: bounds.midY)

        if cropEnabled {
            let fitScale = min(bounds.width / naturalSize.width, bounds.height / naturalSize.height)
            let fitted = CGSize(width: naturalSize.width * fitScale, height: naturalSize.height * fitScale)
            let cover = max(bounds.width / fitted.width, bounds.height / fitted.height)
            let total = cover * max(state.zoom, 1)   // 裁剪模式下不允许缩到 1 以下导致露黑边
            let limits = panLimits(state: state, bounds: bounds.size, naturalSize: naturalSize)
            let ox = min(max(state.offsetX, -limits.x), limits.x)
            let oy = min(max(state.offsetY, -limits.y), limits.y)
            layer.setAffineTransform(CGAffineTransform(translationX: ox, y: oy).scaledBy(x: total, y: total))
        } else {
            var transform = CGAffineTransform(translationX: state.offsetX, y: state.offsetY)
            if state.zoom != 1 {
                transform = transform.scaledBy(x: state.zoom, y: state.zoom)
            }
            layer.setAffineTransform(transform)
        }
        CATransaction.commit()
    }
}

/// 屏幕方向控制（公开 API：UIApplicationDelegate 的 supportedInterfaceOrientationsFor + UIWindowScene.requestGeometryUpdate）。
/// - 播放页只做「竖屏 / 横屏」切换，不提供画面旋转；
/// - 锁定掩码保存在 currentMask，AppDelegate 返回它，保证旋转后不会被设备方向立刻改回去。
enum OrientationControl {
    static private(set) var currentMask: UIInterfaceOrientationMask = .portrait

    static func lock(_ orientation: UIInterfaceOrientation) {
        let mask = mask(for: orientation)
        currentMask = mask
        applyGeometry(mask)
    }

    static func unlockAll() {
        currentMask = .allButUpsideDown
        applyGeometry(.allButUpsideDown)
    }

    private static func applyGeometry(_ mask: UIInterfaceOrientationMask) {
        DispatchQueue.main.async {
            guard let scene = activeScene() else { return }
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask))
            scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        }
    }

    /// 进入播放页前按视频宽高比预锁定方向，避免「先竖屏再旋转」的闪跳。
    /// - Parameter landscape: 视频是否横屏
    static func prepareForPlayback(landscape: Bool) {
        lock(landscape ? .landscapeRight : .portrait)
    }

    /// 当前是否已锁定为横屏（同步读取掩码，不受异步 geometry 更新影响）。
    static var isLockedLandscape: Bool {
        currentMask == .landscapeLeft || currentMask == .landscapeRight || currentMask == .landscape
    }

    static func isLandscape() -> Bool {
        switch currentInterfaceOrientation() {
        case .landscapeLeft, .landscapeRight: return true
        default: return false
        }
    }

    static func currentInterfaceOrientation() -> UIInterfaceOrientation {
        activeScene()?.interfaceOrientation ?? .portrait
    }

    /// 按当前界面方向重新锁定（保持横竖屏状态，不翻转左右）。
    static func relockCurrent() {
        let orientation = currentInterfaceOrientation()
        switch orientation {
        case .landscapeLeft: lock(.landscapeLeft)
        case .landscapeRight: lock(.landscapeRight)
        default: lock(.portrait)
        }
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
        default: return .portrait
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
