import Foundation
import AVFoundation
import AVKit

/// 画中画控制器封装。返回时默认开启画中画，让视频继续悬浮播放。
final class PictureInPictureController: NSObject, AVPictureInPictureControllerDelegate {
    private var controller: AVPictureInPictureController?
    private var layer: AVPlayerLayer?
    var onRestore: (() -> Void)?

    func setup(with playerLayer: AVPlayerLayer) {
        guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
        self.layer = playerLayer
        if let existing = controller, existing.playerLayer === playerLayer { return }
        guard let pip = AVPictureInPictureController(playerLayer: playerLayer) else { return }
        pip.delegate = self
        pip.canStartPictureInPictureAutomaticallyFromInline = true
        controller = pip

        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    var isSupported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    func start() {
        guard let controller, controller.isPictureInPicturePossible, !controller.isPictureInPictureActive else { return }
        controller.startPictureInPicture()
    }

    func stop() {
        guard let controller, controller.isPictureInPictureActive else { return }
        controller.stopPictureInPicture()
    }

    // MARK: - Delegate

    func pictureInPictureControllerWillStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        // 进入画中画后 App 退到后台，保持播放
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) {
        print("PiP 启动失败: \(error.localizedDescription)")
    }
}
