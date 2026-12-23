import SwiftUI
import AVFoundation
import UIKit
import QuartzCore

/// 单指手势区域判定
enum PanAxis {
    case brightness   // 左侧上下：亮度
    case volume       // 右侧上下：音量
    case seek         // 左右横滑：进度
}

/// 持有 PlayerLayerView 引用的轻量容器（普通 class，不触发 SwiftUI 更新），
/// 供播放页在 layer 入窗、尺寸就绪后绑定画中画控制器。
final class PlayerSurfaceHandle {
    weak var view: PlayerLayerView?
    init() {}
}

/// 承载 AVPlayerLayer 的 UIView，直接用 touches 处理手势，避免多个 UIGestureRecognizer 互相抢手势导致失效。
/// - 单指：轻点显示/隐藏控制层；双击播放/暂停；拖动按方向判定 亮度（左半屏上下）/ 音量（右半屏上下）/ 进度（横滑）
/// - 双指：捏合缩放画面；双指移动拖动画面位置（可同时进行）
final class PlayerLayerView: UIView {
    let playerLayer = AVPlayerLayer()

    var isInteractionEnabled = true {
        didSet {
            if !isInteractionEnabled { cancelSpeedLongPress() }
        }
    }

    var onTap: (() -> Void)?
    /// 双击回调带点击位置（屏幕坐标），供播放页按左/中/右分区做「快退 / 播放暂停 / 快进」
    var onDoubleTap: ((CGPoint) -> Void)?
    var onPanBegan: ((PanAxis) -> Void)?
    var onPanChanged: ((PanAxis, CGFloat) -> Void)?
    var onPanEnded: ((PanAxis) -> Void)?
    var onTwoFingerBegan: (() -> Void)?
    var onTwoFingerChanged: ((CGFloat, CGPoint) -> Void)?
    var onTwoFingerEnded: (() -> Void)?
    /// 长按画面临时倍速播放（规避播放键触摸层不生效的问题；与播放键长按共用同一套逻辑）
    var onSpeedLongPressBegan: (() -> Void)?
    var onSpeedLongPressEnded: (() -> Void)?
    var baselineProvider: ((PanAxis) -> CGFloat)?

    private enum TouchMode {
        case idle
        case single
        case twoFinger
    }

    private var mode: TouchMode = .idle
    private var orderedTouches: [UITouch] = []

    // 单指状态
    private var activeAxis: PanAxis?
    private var panBaseline: CGFloat = 0
    private var singleStartPoint: CGPoint = .zero
    private var singleStartTime: TimeInterval = 0
    private var tapCandidate = false
    private var didMove = false
    private var lastTapTime: TimeInterval = 0
    private var singleTapWork: DispatchWorkItem?

    // 长按倍速状态
    private var speedLongPressWork: DispatchWorkItem?
    private var speedLongPressActive = false

    // 双指状态
    private var twoStartDistance: CGFloat = 1
    private var twoStartMidpoint: CGPoint = .zero

    // 当前已应用的画面变换与视频自然尺寸（bounds 变化时重放）
    private var appliedTransform = PlayerTransform.State()
    private var appliedNaturalSize: CGSize = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        isMultipleTouchEnabled = true
        playerLayer.videoGravity = .resizeAspect
        layer.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        singleTapWork?.cancel()
        speedLongPressWork?.cancel()
    }

    // MARK: - 长按倍速（画面区域）

    /// 单指按住不动 0.35 秒触发临时倍速；一旦移动超过阈值或抬起就取消/结束。
    private func scheduleSpeedLongPress() {
        speedLongPressWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self,
                  self.mode == .single,
                  self.tapCandidate,
                  !self.didMove,
                  self.isInteractionEnabled else { return }
            self.speedLongPressActive = true
            self.tapCandidate = false
            self.onSpeedLongPressBegan?()
        }
        speedLongPressWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func cancelSpeedLongPress() {
        speedLongPressWork?.cancel()
        speedLongPressWork = nil
        if speedLongPressActive {
            speedLongPressActive = false
            onSpeedLongPressEnded?()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0 else { return }
        PlayerTransform.apply(appliedTransform, to: playerLayer, in: bounds, naturalSize: appliedNaturalSize)
    }

    /// SwiftUI 每次状态变化都会调用，把最新画面状态应用到 layer。
    /// naturalSize 传 nil 时沿用上次尺寸（画中画还原等场景）。
    func apply(_ state: PlayerTransform.State, naturalSize: CGSize? = nil) {
        appliedTransform = state
        if let naturalSize { appliedNaturalSize = naturalSize }
        guard bounds.width > 0, bounds.height > 0 else { return }
        PlayerTransform.apply(state, to: playerLayer, in: bounds, naturalSize: appliedNaturalSize)
    }

    // MARK: - 触摸处理

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard isInteractionEnabled else { return }
        for touch in touches where !orderedTouches.contains(touch) {
            orderedTouches.append(touch)
        }

        if orderedTouches.count >= 2 {
            // 第二根手指按下：进入双指模式，取消未完成的单指逻辑
            if mode == .single {
                if let axis = activeAxis { onPanEnded?(axis) }
                activeAxis = nil
                singleTapWork?.cancel()
                singleTapWork = nil
                tapCandidate = false
            }
            cancelSpeedLongPress()
            mode = .twoFinger
            let points = orderedTouches.prefix(2).map { $0.location(in: self) }
            twoStartDistance = max(distance(points[0], points[1]), 1)
            twoStartMidpoint = midpoint(points[0], points[1])
            onTwoFingerBegan?()
        } else if orderedTouches.count == 1 {
            mode = .single
            activeAxis = nil
            didMove = false
            tapCandidate = true
            singleStartPoint = orderedTouches[0].location(in: self)
            singleStartTime = CACurrentMediaTime()
            scheduleSpeedLongPress()
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard isInteractionEnabled, !orderedTouches.isEmpty else { return }

        // 长按倍速生效期间忽略移动，画面不缩放/不调亮度音量/不拖进度，直到松手
        if speedLongPressActive { return }

        if mode == .twoFinger {
            let active = orderedTouches.filter { $0.phase != .ended && $0.phase != .cancelled }
            guard active.count >= 2 else { return }
            let points = active.prefix(2).map { $0.location(in: self) }
            let currentDistance = max(distance(points[0], points[1]), 1)
            let scale = currentDistance / twoStartDistance
            let mid = midpoint(points[0], points[1])
            let translation = CGPoint(x: mid.x - twoStartMidpoint.x, y: mid.y - twoStartMidpoint.y)
            onTwoFingerChanged?(scale, translation)
            return
        }

        guard mode == .single, let touch = orderedTouches.first else { return }
        let point = touch.location(in: self)
        let dx = point.x - singleStartPoint.x
        let dy = point.y - singleStartPoint.y

        if activeAxis == nil {
            // 触摸抖动阈值，超过后才判定手势方向
            if !didMove && hypot(dx, dy) < 10 { return }
            didMove = true
            // 开始滑动后取消尚未成立的长按倍速
            speedLongPressWork?.cancel()
            speedLongPressWork = nil
            let axis: PanAxis
            if abs(dx) > abs(dy) * 1.2 {
                axis = .seek
            } else {
                axis = singleStartPoint.x < bounds.midX ? .brightness : .volume
            }
            activeAxis = axis
            panBaseline = baselineProvider?(axis) ?? 0
            tapCandidate = false
            onPanBegan?(axis)
        }

        guard let axis = activeAxis else { return }
        let w = max(bounds.width, 1)
        let h = max(bounds.height, 1)
        let delta: CGFloat
        switch axis {
        case .seek:
            // 横向滑过整屏宽度的约 80% 即走完整段进度
            delta = dx / w * 1.25
        case .brightness, .volume:
            // 纵向滑过屏幕高度约 66% 即走完 0~100%
            delta = -dy / h * 1.5
        }
        onPanChanged?(axis, delta)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        finishTouches(touches, cancelled: false)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        finishTouches(touches, cancelled: true)
    }

    private func finishTouches(_ touches: Set<UITouch>, cancelled: Bool) {
        let wasTwoFinger = (mode == .twoFinger)
        orderedTouches.removeAll { touches.contains($0) }

        // 长按倍速期间松手（或被打断）：结束倍速、恢复原速，且不触发单击/双击
        speedLongPressWork?.cancel()
        speedLongPressWork = nil
        if speedLongPressActive {
            speedLongPressActive = false
            tapCandidate = false
            onSpeedLongPressEnded?()
        }

        if wasTwoFinger {
            let remaining = orderedTouches.filter { $0.phase != .ended && $0.phase != .cancelled }.count
            if remaining < 2 {
                onTwoFingerEnded?()
                mode = .idle
                orderedTouches.removeAll()
            }
            return
        }

        guard mode == .single else { return }

        if let axis = activeAxis {
            onPanEnded?(axis)
            activeAxis = nil
            tapCandidate = false
        }

        if tapCandidate && !cancelled && !didMove {
            let now = CACurrentMediaTime()
            let duration = now - singleStartTime
            if duration < 0.35 {
                if now - lastTapTime < 0.32 {
                    // 双击：带上点击位置，交播放页按分区处理
                    singleTapWork?.cancel()
                    singleTapWork = nil
                    lastTapTime = 0
                    onDoubleTap?(singleStartPoint)
                } else {
                    // 延迟触发单击，避免双击时误切控制层
                    lastTapTime = now
                    let work = DispatchWorkItem { [weak self] in
                        self?.singleTapWork = nil
                        self?.onTap?()
                    }
                    singleTapWork?.cancel()
                    singleTapWork = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
                }
            }
        }

        if orderedTouches.isEmpty || orderedTouches.allSatisfy({ $0.phase == .ended || $0.phase == .cancelled }) {
            mode = .idle
            orderedTouches.removeAll()
        }
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }

    private func midpoint(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
        CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
    }
}

/// SwiftUI 包装：状态（画面变换、是否可交互）由 SwiftUI 声明式驱动，保证点击切换必定生效。
struct PlayerView: UIViewRepresentable {
    let player: AVPlayer
    let transform: PlayerTransform.State
    let naturalSize: CGSize
    let surface: PlayerSurfaceHandle
    let isInteractionEnabled: Bool
    let onTap: () -> Void
    let onDoubleTap: (CGPoint) -> Void
    let onPanBegan: (PanAxis) -> Void
    let onPanChanged: (PanAxis, CGFloat) -> Void
    let onPanEnded: (PanAxis) -> Void
    let onTwoFingerBegan: () -> Void
    let onTwoFingerChanged: (CGFloat, CGPoint) -> Void
    let onTwoFingerEnded: () -> Void
    let onSpeedLongPressBegan: () -> Void
    let onSpeedLongPressEnded: () -> Void
    let baselineProvider: (PanAxis) -> CGFloat

    func makeUIView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.playerLayer.player = player
        bind(view)
        surface.view = view
        return view
    }

    func updateUIView(_ uiView: PlayerLayerView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
        bind(uiView)
        uiView.apply(transform, naturalSize: naturalSize)
    }

    private func bind(_ view: PlayerLayerView) {
        view.isInteractionEnabled = isInteractionEnabled
        view.onTap = onTap
        view.onDoubleTap = onDoubleTap
        view.onPanBegan = onPanBegan
        view.onPanChanged = onPanChanged
        view.onPanEnded = onPanEnded
        view.onTwoFingerBegan = onTwoFingerBegan
        view.onTwoFingerChanged = onTwoFingerChanged
        view.onTwoFingerEnded = onTwoFingerEnded
        view.onSpeedLongPressBegan = onSpeedLongPressBegan
        view.onSpeedLongPressEnded = onSpeedLongPressEnded
        view.baselineProvider = baselineProvider
    }
}
