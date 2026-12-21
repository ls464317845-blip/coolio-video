import SwiftUI
import AVFoundation
import UIKit

/// 手势区域判定
enum PanAxis {
    case brightness   // 左侧上下
    case volume       // 右侧上下
    case seek         // 前后（水平）
}

/// 承载 AVPlayerLayer 的 UIView，负责原始手势识别。
final class PlayerLayerView: UIView {
    let playerLayer = AVPlayerLayer()

    var onTap: (() -> Void)?
    var onDoubleTap: (() -> Void)?
    var onPanBegan: ((PanAxis) -> Void)?
    var onPanChanged: ((PanAxis, CGFloat) -> Void)?  // 归一化增量 [-1, 1]
    var onPanEnded: (() -> Void)?
    var onPinch: ((CGFloat) -> Void)?

    private var panAxis: PanAxis?
    private var panStart: CGPoint = .zero
    private var lastPanValue: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        playerLayer.videoGravity = .resizeAspect
        layer.addSublayer(playerLayer)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.numberOfTapsRequired = 1
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        tap.require(toFail: doubleTap)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.minimumNumberOfTouches = 1
        pan.maximumNumberOfTouches = 1
        pan.delegate = self

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))

        addGestureRecognizer(tap)
        addGestureRecognizer(doubleTap)
        addGestureRecognizer(pan)
        addGestureRecognizer(pinch)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        playerLayer.frame = bounds
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        onTap?()
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        onDoubleTap?()
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let location = gesture.location(in: self)
        let translation = gesture.translation(in: self)
        let h = max(1, bounds.height)
        let w = max(1, bounds.width)

        switch gesture.state {
        case .began:
            panStart = location
            lastPanValue = 0
            // 依据起点区域预设轴向，水平滑动优先判定为 seek
            if location.x < w * 0.28 {
                panAxis = .brightness
            } else if location.x > w * 0.72 {
                panAxis = .volume
            } else {
                panAxis = .seek
            }
            onPanBegan?(panAxis ?? .seek)

        case .changed:
            guard let axis = panAxis else { return }
            let value: CGFloat
            switch axis {
            case .brightness, .volume:
                // 上滑为正，代表增大
                value = -translation.y / h
            case .seek:
                value = translation.x / w
            }
            let delta = value - lastPanValue
            lastPanValue = value
            onPanChanged?(axis, delta)

        case .ended, .cancelled:
            onPanEnded?()
            panAxis = nil
            lastPanValue = 0

        default:
            break
        }
    }

    @objc private func handlePinch(_ gesture: UIPinchGestureRecognizer) {
        guard gesture.state == .changed else { return }
        onPinch?(gesture.velocity)
        gesture.scale = 1
    }
}

extension PlayerLayerView: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // 允许缩放与其它手势共存
        if gestureRecognizer is UIPinchGestureRecognizer || other is UIPinchGestureRecognizer {
            return true
        }
        return false
    }
}

/// SwiftUI 包装
struct PlayerView: UIViewRepresentable {
    let player: AVPlayer
    var onTap: (() -> Void)?
    var onDoubleTap: (() -> Void)?
    var onPanBegan: ((PanAxis) -> Void)?
    var onPanChanged: ((PanAxis, CGFloat) -> Void)?
    var onPanEnded: (() -> Void)?
    var onPinch: ((CGFloat) -> Void)?
    var onLayerReady: ((AVPlayerLayer) -> Void)?

    func makeUIView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.playerLayer.player = player
        onLayerReady?(view.playerLayer)
        return view
    }

    func updateUIView(_ uiView: PlayerLayerView, context: Context) {
        uiView.playerLayer.player = player
        uiView.onTap = onTap
        uiView.onDoubleTap = onDoubleTap
        uiView.onPanBegan = onPanBegan
        uiView.onPanChanged = onPanChanged
        uiView.onPanEnded = onPanEnded
        uiView.onPinch = onPinch
    }
}
