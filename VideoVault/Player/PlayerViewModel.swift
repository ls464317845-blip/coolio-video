import Foundation
import AVFoundation
import Combine
import SwiftUI

/// 播放器状态与逻辑，参考开源播放器（VLC / Infuse / nPlayer）设计。
final class PlayerViewModel: ObservableObject {
    let player = AVPlayer()

    @Published var isPlaying = false
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var buffered: Double = 0
    @Published var speed: Double = 1.0
    @Published var isLocked = false
    @Published var showControls = true
    /// 视频自然尺寸（宽高比），用于自动判断横屏 / 竖屏播放
    @Published var naturalSize: CGSize = .zero

    var loopEnabled = false
    /// 解码器偏好（由设置/播放页注入）
    var decoderMode: DecoderMode = .auto
    /// 当前视频的稳定 ID（播放结束/切集时用于清除或写入播放进度）
    var progressKey: String = ""
    var onReachedEnd: (() -> Void)?

    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var itemCancellables = Set<AnyCancellable>()
    private var cancellables = Set<AnyCancellable>()
    private var pendingSeek: Double?

    init() {
        // 与系统播放状态保持同步（缓冲、被中断、自然播完都会回到 paused）
        player.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self else { return }
                if status == .playing {
                    if !self.isPlaying { self.isPlaying = true }
                } else if status == .paused {
                    if self.isPlaying { self.isPlaying = false }
                }
            }
            .store(in: &cancellables)

        let interval = CMTime(value: 1, timescale: 4)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            guard let self else { return }
            let t = CMTimeGetSeconds(time)
            if t.isFinite, abs(t - self.currentTime) > 0.001 {
                self.currentTime = t
            }
        }
    }

    deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    }

    // MARK: - 加载

    func load(url: URL) {
        // 清理上一条视频的监听，避免切集后叠加观察者
        itemCancellables.removeAll()
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        pendingSeek = nil
        duration = 0
        currentTime = 0
        buffered = 0
        naturalSize = .zero

        // iOS 主流解码栈：AVFoundation + VideoToolbox。
        // AVPlayer 不提供公开的「强制软解」开关，这里用 AVURLAsset 精确加载选项表达解码偏好：
        // auto=系统默认，hardware=快速加载（硬解优先），software=精确加载（兼容性优先）。
        let item: AVPlayerItem
        switch decoderMode {
        case .auto:
            item = AVPlayerItem(url: url)
        case .hardware:
            let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])
            item = AVPlayerItem(asset: asset)
        case .software:
            let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            item = AVPlayerItem(asset: asset)
        }
        player.automaticallyWaitsToMinimizeStalling = false
        player.replaceCurrentItem(with: item)

        // 观察展示尺寸（已考虑视频旋转），供播放页按宽高比自动判断横屏 / 竖屏。
        // AVAsset.naturalSize 在 iOS 不可用，presentationSize 是 iOS 上的正确公开方式。
        item.publisher(for: \.presentationSize)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] size in
                guard let self, let item, self.player.currentItem === item else { return }
                if size.width > 0, size.height > 0 {
                    self.naturalSize = size
                }
            }
            .store(in: &itemCancellables)

        item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] status in
                guard let self, let item, status == .readyToPlay else { return }
                let d = item.duration.seconds
                if d.isFinite, d > 0 { self.duration = d }
                if let pending = self.pendingSeek {
                    self.pendingSeek = nil
                    self.applySeek(pending)
                }
                if self.isPlaying {
                    self.player.rate = Float(self.speed)
                }
            }
            .store(in: &itemCancellables)

        item.publisher(for: \.loadedTimeRanges)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] ranges in
                guard let range = ranges.first?.timeRangeValue else { return }
                let end = CMTimeGetSeconds(CMTimeAdd(range.start, range.duration))
                if end.isFinite { self?.buffered = end }
            }
            .store(in: &itemCancellables)

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            if self.loopEnabled {
                self.player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
                self.player.playImmediately(atRate: Float(self.speed))
            } else {
                self.isPlaying = false
                if self.duration > 0 { self.currentTime = self.duration }
                self.onReachedEnd?()
            }
        }
    }

    // MARK: - 播放控制

    func play() {
        isPlaying = true
        if speed == 1.0 {
            player.play()
        } else {
            player.playImmediately(atRate: Float(speed))
        }
    }

    func pause() {
        player.pause()
        isPlaying = false
    }

    func togglePlay() {
        if isPlaying { pause() } else { play() }
    }

    /// 跳转；即使视频尚未 ready（duration 未知）也会记住目标位置，ready 后自动应用。
    func seek(to seconds: Double) {
        let target = max(0, seconds)
        if duration > 0 {
            let clamped = min(target, duration)
            pendingSeek = nil
            currentTime = clamped
            applySeek(clamped)
        } else {
            pendingSeek = target
            currentTime = target
            applySeek(target)
        }
    }

    private func applySeek(_ seconds: Double) {
        let time = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func skip(_ delta: Double) {
        seek(to: currentTime + delta)
    }

    func setSpeed(_ value: Double) {
        speed = value
        // 播放中立即生效；暂停时只记录倍率，恢复播放时按该倍率启动
        if isPlaying || player.timeControlStatus == .playing || player.rate != 0 {
            player.rate = Float(value)
        }
    }

    /// 以指定倍速立即开始播放（长按快播用）：不管当前是播放、暂停还是缓冲中都直接生效。
    func playAtSpeed(_ value: Double) {
        let clamped = max(0.1, value)
        speed = clamped
        isPlaying = true
        player.playImmediately(atRate: Float(clamped))
    }

    func rewindToStart() {
        seek(to: 0)
    }

    func stop() {
        player.pause()
        isPlaying = false
        player.replaceCurrentItem(with: nil)
    }
}
