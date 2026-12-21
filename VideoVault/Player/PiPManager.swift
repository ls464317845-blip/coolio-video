import Foundation
import AVFoundation
import AVKit
import SwiftUI
import UIKit

/// 画中画管理器（单例）。
/// 画中画真正可用的关键点：
/// 1) 音频会话必须在播放前设为 .playback 并激活；
/// 2) AVPictureInPictureController 必须在 layer 已进入窗口、且已有视频轨道后创建；
/// 3) 控制器必须被强引用持有（本单例持有），否则退出播放页后 piP 立即销毁；
/// 4) 用 KVO 观察 isPictureInPicturePossible，等它为 true 再 start。
final class PiPManager: NSObject, ObservableObject, AVPictureInPictureControllerDelegate {
    static let shared = PiPManager()

    @Published private(set) var isSupported = AVPictureInPictureController.isPictureInPictureSupported()
    @Published private(set) var isPossible = false
    @Published private(set) var isActive = false

    private var controller: AVPictureInPictureController?
    private var playerLayer: AVPlayerLayer?
    private var possibleObservation: NSKeyValueObservation?
    private var activeObservation: NSKeyValueObservation?

    private override init() { super.init() }

    /// 播放前调用，确保音频会话正确（画中画与后台播放的前提）。
    static func prepareAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback, options: [])
        try? session.setActive(true, options: [])
    }

    /// 在播放器 layer 就绪后绑定。可重复调用，会复用已有控制器。
    func attach(playerLayer: AVPlayerLayer) {
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            isSupported = false
            return
        }
        isSupported = true
        Self.prepareAudioSession()

        if let controller, controller.playerLayer === playerLayer { return }

        possibleObservation?.invalidate()
        activeObservation?.invalidate()
        controller = nil

        let pip = AVPictureInPictureController(playerLayer: playerLayer)
        guard let pip else { return }
        pip.delegate = self
        if #available(iOS 15.0, *) {
            pip.canStartPictureInPictureAutomaticallyFromInline = true
        }
        controller = pip
        self.playerLayer = playerLayer

        possibleObservation = pip.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] obj, _ in
            DispatchQueue.main.async { self?.isPossible = obj.isPictureInPicturePossible }
        }
        activeObservation = pip.observe(\.isPictureInPictureActive, options: [.initial, .new]) { [weak self] obj, _ in
            DispatchQueue.main.async { self?.isActive = obj.isPictureInPictureActive }
        }
    }

    /// 立即尝试开启画中画；若尚未就绪，会延迟重试若干次。
    func start(retry: Int = 12) {
        Self.prepareAudioSession()
        guard let controller else {
            if retry > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                    self?.start(retry: retry - 1)
                }
            }
            return
        }
        if controller.isPictureInPictureActive { return }
        if controller.isPictureInPicturePossible {
            controller.startPictureInPicture()
        } else if retry > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                self?.start(retry: retry - 1)
            }
        }
    }

    func stop() {
        guard let controller, controller.isPictureInPictureActive else { return }
        controller.stopPictureInPicture()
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

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        DispatchQueue.main.async { completionHandler(true) }
    }
}
