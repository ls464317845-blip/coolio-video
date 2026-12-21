import Foundation
import AVFoundation
import AVKit
import SwiftUI
import UIKit

extension Notification.Name {
    /// 用户点击画中画窗口的「还原」按钮，需要重新打开播放页。
    static let pipRestoreRequested = Notification.Name("vv.pipRestoreRequested")
}

/// 画中画管理器（单例，按 Apple 公开 API 实现）。
///
/// 关键点（之前无效/退出后断掉的根因）：
/// 1) 音频会话必须先设为 `.playback` 并激活，Info.plist 打开 `UIBackgroundModes: audio`；
/// 2) `AVPictureInPictureController(playerLayer:)` 要求 layer 已经在窗口层级中、有非零尺寸、
///    且关联的 AVPlayer 已有 currentItem —— 所以播放页会轮询这些条件满足后再调用 `attach`；
/// 3) 退出播放页时播放页视图会被销毁，必须由本单例强引用 layer 和 player，播放器才不会被释放/暂停；
///    （之前 PlayerScreen.onDisappear 在 PiP 尚未激活时就调用了 model.stop()，导致画中画马上失效）
/// 4) 用 KVO 观察 `isPictureInPicturePossible`，为 true 才调用 `startPictureInPicture()`，否则按 0.25s 重试；
/// 5) 控制器 delegate 回调里处理开始/失败/停止，以及「还原播放界面」。
final class PiPManager: NSObject, ObservableObject, AVPictureInPictureControllerDelegate {
    static let shared = PiPManager()

    @Published private(set) var isSupported = AVPictureInPictureController.isPictureInPictureSupported()
    @Published private(set) var isPossible = false
    @Published private(set) var isActive = false

    /// 已请求开启但尚未收到 willStart 回调（播放页退出时据此判断不要 stop 播放器）
    private(set) var isStarting = false
    var isActiveOrPending: Bool { isActive || isStarting }

    private var controller: AVPictureInPictureController?
    private var playerLayer: AVPlayerLayer?
    private var retainedPlayer: AVPlayer?
    private var possibleObservation: NSKeyValueObservation?
    private var activeObservation: NSKeyValueObservation?

    private var pendingRestoreItem: VideoItem?
    private var restoreRequested = false
    private var pauseIfStartFails = false
    private var startToken = 0

    private override init() { super.init() }

    // MARK: - 音频会话

    /// 播放前调用，确保音频会话为后台播放类型（画中画与后台音频的前提）。
    static func prepareAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .moviePlayback, options: [])
            try session.setActive(true, options: [])
        } catch {
            print("AVAudioSession 配置失败: \(error.localizedDescription)")
        }
    }

    // MARK: - 绑定 layer

    /// 在 playerLayer 已进入窗口、尺寸非零、已有播放项后调用；可重复调用，同一 layer 复用控制器。
    func attach(playerLayer: AVPlayerLayer) {
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            isSupported = false
            return
        }
        isSupported = true
        Self.prepareAudioSession()

        if controller != nil, self.playerLayer === playerLayer {
            return
        }

        possibleObservation?.invalidate()
        activeObservation?.invalidate()
        possibleObservation = nil
        activeObservation = nil
        controller?.delegate = nil
        controller = nil

        guard let pip = AVPictureInPictureController(playerLayer: playerLayer) else {
            isPossible = false
            return
        }
        pip.delegate = self
        pip.canStartPictureInPictureAutomaticallyFromInline = true

        controller = pip
        self.playerLayer = playerLayer
        self.retainedPlayer = playerLayer.player

        possibleObservation = pip.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] obj, _ in
            let value = obj.isPictureInPicturePossible
            DispatchQueue.main.async { self?.isPossible = value }
        }
        activeObservation = pip.observe(\.isPictureInPictureActive, options: [.initial, .new]) { [weak self] obj, _ in
            let value = obj.isPictureInPictureActive
            DispatchQueue.main.async { self?.isActive = value }
        }
    }

    // MARK: - 开启 / 关闭

    /// 请求开启画中画。
    /// - Parameter restoreItem: 从播放页退出时传入；用户在画中画窗口点击「还原」时会重新打开该视频。
    func start(restoreItem: VideoItem? = nil) {
        guard isSupported else { return }
        Self.prepareAudioSession()
        if let restoreItem {
            pendingRestoreItem = restoreItem
            pauseIfStartFails = true
        }
        startToken += 1
        let token = startToken
        isStarting = true
        attemptStart(remaining: 16, token: token)
    }

    private func attemptStart(remaining: Int, token: Int) {
        guard token == startToken else { return }
        guard let controller else {
            if remaining > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                    self?.attemptStart(remaining: remaining - 1, token: token)
                }
            } else {
                failStart()
            }
            return
        }
        if controller.isPictureInPictureActive {
            isStarting = false
            return
        }
        if controller.isPictureInPicturePossible {
            controller.startPictureInPicture()
            // 超时保护：系统未回调时复位状态，避免一直停在「开启中」
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { [weak self] in
                guard let self, token == self.startToken else { return }
                if !self.isActive && !controller.isPictureInPictureActive {
                    self.failStart()
                }
            }
        } else if remaining > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                self?.attemptStart(remaining: remaining - 1, token: token)
            }
        } else {
            failStart()
        }
    }

    private func failStart() {
        isStarting = false
        if pauseIfStartFails {
            retainedPlayer?.pause()
            pauseIfStartFails = false
        }
    }

    func stop() {
        startToken += 1
        isStarting = false
        guard let controller, controller.isPictureInPictureActive else { return }
        controller.stopPictureInPicture()
    }

    // MARK: - AVPictureInPictureControllerDelegate

    func pictureInPictureControllerWillStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        DispatchQueue.main.async {
            self.isActive = true
            self.isStarting = false
            self.pauseIfStartFails = false
        }
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        DispatchQueue.main.async {
            self.isActive = true
            self.isStarting = false
        }
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        DispatchQueue.main.async {
            self.isActive = false
            self.isStarting = false
            self.retainedPlayer?.pause()
            let shouldRestore = self.restoreRequested
            let item = self.pendingRestoreItem
            self.restoreRequested = false
            self.pendingRestoreItem = nil
            self.pauseIfStartFails = false
            if shouldRestore, let item {
                NotificationCenter.default.post(name: .pipRestoreRequested, object: item)
            }
        }
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) {
        DispatchQueue.main.async {
            self.isActive = false
            self.failStart()
            print("PiP 启动失败: \(error.localizedDescription)")
        }
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        restoreRequested = true
        DispatchQueue.main.async { completionHandler(true) }
    }
}
