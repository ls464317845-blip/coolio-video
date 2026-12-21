import Foundation
import AVFoundation
import AVKit
import SwiftUI

/// 画中画控制器封装。
/// 关键点：AVPictureInPictureController 必须在 layer 进入窗口层级、且视频已有可用的视频轨道后创建，
/// 否则 isPictureInPicturePossible 一直为 false，按钮点击无反应。这里用 KVO 观察状态变化。
final class PictureInPictureController: NSObject, ObservableObject, AVPictureInPictureControllerDelegate {
    @Published private(set) var isSupported = AVPictureInPictureController.isPictureInPictureSupported()
    @Published private(set) var isPossible = false
    @Published private(set) var isActive = false

    private var controller: AVPictureInPictureController?
    private var possibleObservation: NSKeyValueObservation?
    private var activeObservation: NSKeyValueObservation?

    private static func configureAudioSession() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [])
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    /// 在播放器 layer 就绪（进入视图层级）后调用，配置 audio session 并创建控制器。
    func setup(with playerLayer: AVPlayerLayer) {
        guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
        Self.configureAudioSession()

        if let controller, controller.playerLayer === playerLayer { return }

        possibleObservation?.invalidate()
        activeObservation?.invalidate()

        guard let pip = AVPictureInPictureController(playerLayer: playerLayer) else { return }
        pip.delegate = self
        pip.canStartPictureInPictureAutomaticallyFromInline = true
        controller = pip

        possibleObservation = pip.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] obj, _ in
            DispatchQueue.main.async { self?.isPossible = obj.isPictureInPicturePossible }
        }
        activeObservation = pip.observe(\.isPictureInPictureActive, options: [.initial, .new]) { [weak self] obj, _ in
            DispatchQueue.main.async { self?.isActive = obj.isPictureInPictureActive }
        }
    }

    func start() {
        guard let controller else { return }
        Self.configureAudioSession()
        if controller.isPictureInPictureActive { return }
        guard controller.isPictureInPicturePossible else { return }
        controller.startPictureInPicture()
    }

    func stop() {
        guard let controller, controller.isPictureInPictureActive else { return }
        controller.stopPictureInPicture()
    }

    deinit {
        possibleObservation?.invalidate()
        activeObservation?.invalidate()
    }

    // MARK: - Delegate

    func pictureInPictureControllerWillStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        DispatchQueue.main.async { self.isActive = true }
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        DispatchQueue.main.async { self.isActive = false }
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) {
        print("PiP 启动失败: \(error.localizedDescription)")
    }
}
