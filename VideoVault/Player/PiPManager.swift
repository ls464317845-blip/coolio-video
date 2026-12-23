import Foundation
import AVFoundation
import AVKit
import SwiftUI
import UIKit

extension Notification.Name {
    /// 用户点击画中画窗口的「还原」按钮，回到播放页（播放页仍在，保持原有画面/音量/亮度/横竖屏状态）。
    static let pipRestoreRequested = Notification.Name("vv.pipRestoreRequested")
}

/// 画中画管理器（单例，严格按 Apple 公开 API 实现）。
///
/// 行为约定：
/// 1) 播放页点「返回」只退出播放，不会进入画中画；
/// 2) 播放中回到桌面（App 进入后台）时自动进入画中画：优先依赖 `canStartPictureInPictureAutomaticallyFromInline`，
///    并在 0.35s 后兜底主动请求一次（后台音频模式处于播放状态，主线程定时器仍会执行）；
/// 3) 从画中画点「还原」回到播放页时，不重置任何播放器状态，仅保持播放并重新应用缩放/平移/横竖屏；
/// 4) 用户点画中画窗口的关闭按钮（非还原）时暂停播放。
///
/// Apple API 要求（也是此前失效的根因）：
/// - `AVPictureInPictureController(playerLayer:)` 要求 layer 已在窗口层级、尺寸非零、player 已有 currentItem；
/// - 音频会话需为 `.playback`，Info.plist 打开 `UIBackgroundModes: audio`；
/// - 退出播放页后 layer/player 会被销毁，因此由本单例强引用 layer 和 player；
/// - 用 KVO 观察 `isPictureInPicturePossible` / `isPictureInPictureActive`，possible 为 true 才调用 `startPictureInPicture()`。
final class PiPManager: NSObject, ObservableObject, AVPictureInPictureControllerDelegate {
    static let shared = PiPManager()

    @Published private(set) var isSupported = AVPictureInPictureController.isPictureInPictureSupported()
    @Published private(set) var isPossible = false
    @Published private(set) var isActive = false

    /// 已请求开启但尚未收到 willStart 回调
    private(set) var isStarting = false
    var isActiveOrPending: Bool { isActive || isStarting }

    /// 是否允许切到后台自动进入画中画（设置项）
    var allowsAutoStartInBackground = true {
        didSet {
            controller?.canStartPictureInPictureAutomaticallyFromInline = allowsAutoStartInBackground
        }
    }

    private var controller: AVPictureInPictureController?
    private var playerLayer: AVPlayerLayer?
    private var retainedPlayer: AVPlayer?
    private var possibleObservation: NSKeyValueObservation?
    private var activeObservation: NSKeyValueObservation?

    private var pendingRestoreItem: VideoItem?
    private var restoreRequested = false
    private var pauseIfStartFails = false
    private var startToken = 0
    private var backgroundToken = 0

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

        if let existing = controller, self.playerLayer === playerLayer, retainedPlayer === playerLayer.player {
            existing.canStartPictureInPictureAutomaticallyFromInline = allowsAutoStartInBackground
            return
        }

        possibleObservation?.invalidate()
        activeObservation?.invalidate()
        possibleObservation = nil
        activeObservation = nil
        controller?.delegate = nil
        // 换到新的 layer/player 时先把旧小窗关掉，避免残留一个无法还原的悬浮窗
        if let old = controller, old.isPictureInPictureActive {
            old.stopPictureInPicture()
        }
        controller = nil

        guard let pip = AVPictureInPictureController(playerLayer: playerLayer) else {
            isPossible = false
            return
        }
        pip.delegate = self
        pip.canStartPictureInPictureAutomaticallyFromInline = allowsAutoStartInBackground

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

    // MARK: - 切到后台自动进入画中画

    /// 播放页进入后台时调用。
    /// 系统若已按 `canStartPictureInPictureAutomaticallyFromInline` 自动开启则什么都不做；
    /// 0.35 秒后仍没开始（且仍在播放）则主动请求一次，失败则暂停播放，避免无画面后台出声。
    func handleEnterBackground(restoreItem: VideoItem, isPlaying: Bool) {
        backgroundToken += 1
        let token = backgroundToken
        pendingRestoreItem = restoreItem
        guard isSupported, allowsAutoStartInBackground, isPlaying else { return }
        pauseIfStartFails = true

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, token == self.backgroundToken else { return }
            guard self.isSupported, self.allowsAutoStartInBackground else { return }
            if self.isActive || self.isStarting { return }
            if let controller = self.controller, controller.isPictureInPictureActive { return }
            guard let player = self.retainedPlayer, player.timeControlStatus == .playing else { return }
            self.start(restoreItem: restoreItem, pauseOnFailure: true)
        }
    }

    func cancelPendingBackgroundStart() {
        backgroundToken += 1
    }

    // MARK: - 开启 / 关闭

    /// 请求开启画中画。
    /// - Parameters:
    ///   - restoreItem: 用于「还原」时关联的视频；播放页本身仍在，仅用于通知。
    ///   - pauseOnFailure: 启动失败时是否暂停播放（后台自动进入时为 true）。
    func start(restoreItem: VideoItem? = nil, pauseOnFailure: Bool = false) {
        guard isSupported else { return }
        Self.prepareAudioSession()
        if let restoreItem { pendingRestoreItem = restoreItem }
        pauseIfStartFails = pauseOnFailure
        startToken += 1
        let token = startToken
        isStarting = true
        attemptStart(remaining: 20, token: token)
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
        backgroundToken += 1
        isStarting = false
        pauseIfStartFails = false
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
            self.pauseIfStartFails = false
            let shouldRestore = self.restoreRequested
            let item = self.pendingRestoreItem
            // 小窗播放期间播放页已退出、无人写进度：停止时把当前位置落盘，
            // 还原后新播放页才能接着小窗的进度继续。
            if let item, !item.isEncrypted, let player = self.retainedPlayer {
                let t = player.currentTime().seconds
                let d = player.currentItem?.duration.seconds ?? 0
                if t.isFinite, d.isFinite, t >= 1, d > 1 {
                    PlaybackProgressStore.shared.update(
                        id: item.id, time: t, duration: d,
                        name: item.name, sourceKey: item.source.key
                    )
                }
            }
            self.restoreRequested = false
            self.pendingRestoreItem = nil
            if shouldRestore, let item {
                // 用户点「还原」：保持播放，通知播放页恢复内联画面与设置
                NotificationCenter.default.post(name: .pipRestoreRequested, object: item)
            } else {
                // 用户点关闭：暂停播放（播放页仍在，回到 App 可继续）
                self.retainedPlayer?.pause()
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
