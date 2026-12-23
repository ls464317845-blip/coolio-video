import Foundation
import AVFoundation
import Combine
import SwiftUI

/// 音轨 / 字幕轨选项（供播放页面板展示）。
struct TrackOption: Identifiable, Hashable {
    let id: String
    let title: String
}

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

    // MARK: 缓冲 / 错误状态
    /// 缓冲中（播放缓冲耗尽或画面停滞），播放页显示加载指示
    @Published var isBuffering = false
    /// 播放失败原因；非 nil 时播放页显示错误面板（重试 / 返回）
    @Published var playbackError: String?

    // MARK: 字幕 / 音轨
    /// 可选字幕轨（内嵌 + 外部文件合并后的展示列表）
    @Published var subtitleOptions: [TrackOption] = []
    /// 当前字幕选择；nil = 关闭
    @Published var selectedSubtitleID: String?
    /// 可选音轨
    @Published var audioOptions: [TrackOption] = []
    /// 当前音轨选择
    @Published var selectedAudioID: String?
    /// 外部字幕当前应显示的文本（内嵌字幕由 AVPlayerLayer 原生渲染，不走这里）
    @Published var subtitleText: String?

    var hasActiveSubtitle: Bool { selectedSubtitleID != nil }

    private var subtitleGroup: AVMediaSelectionGroup?
    private var audioGroup: AVMediaSelectionGroup?
    private var embeddedSubtitleOptions: [AVMediaSelectionOption] = []
    private var embeddedAudioOptions: [AVMediaSelectionOption] = []
    private var externalCandidates: [URL] = []
    private var activeExternalCues: [SubtitleCue] = []
    private var externalLoadToken = 0
    private var selectionsLoadedItem: AVPlayerItem?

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
            // 外部字幕跟随播放时间刷新
            if t.isFinite {
                let next = SubtitleManager.text(at: t, in: self.activeExternalCues)
                if next != self.subtitleText { self.subtitleText = next }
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
        isBuffering = false
        playbackError = nil
        subtitleGroup = nil
        audioGroup = nil
        embeddedSubtitleOptions = []
        embeddedAudioOptions = []
        subtitleOptions = []
        audioOptions = []
        selectedSubtitleID = nil
        selectedAudioID = nil
        activeExternalCues = []
        subtitleText = nil
        externalLoadToken += 1
        selectionsLoadedItem = nil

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
                guard let self, let item, self.player.currentItem === item else { return }
                if status == .failed {
                    self.isBuffering = false
                    self.isPlaying = false
                    self.playbackError = item.error?.localizedDescription ?? "无法播放该文件，可能格式不受支持或文件已损坏"
                    return
                }
                guard status == .readyToPlay else { return }
                self.playbackError = nil
                self.isBuffering = false
                let d = item.duration.seconds
                if d.isFinite, d > 0 { self.duration = d }
                if let pending = self.pendingSeek {
                    self.pendingSeek = nil
                    self.applySeek(pending)
                }
                if self.isPlaying {
                    self.player.rate = Float(self.speed)
                }
                self.loadMediaSelections(for: item)
            }
            .store(in: &itemCancellables)

        // 缓冲状态：耗尽 → 显示加载；跟上 → 隐藏
        item.publisher(for: \.isPlaybackBufferEmpty)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] empty in
                guard let self, let item, self.player.currentItem === item, empty else { return }
                self.isBuffering = true
            }
            .store(in: &itemCancellables)

        item.publisher(for: \.isPlaybackLikelyToKeepUp)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] keepUp in
                guard let self, let item, self.player.currentItem === item, keepUp else { return }
                self.isBuffering = false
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

    // MARK: - 字幕 / 音轨

    /// readyToPlay 后异步加载内嵌字幕组与音轨组（每个 item 只加载一次）。
    private func loadMediaSelections(for item: AVPlayerItem) {
        guard selectionsLoadedItem !== item else { return }
        selectionsLoadedItem = item
        let asset = item.asset

        // 字幕轨对应 AVMediaCharacteristic.legible（含字幕与隐藏字幕）
        asset.loadMediaSelectionGroup(for: .legible) { [weak self, weak item] group, _ in
            guard let self, let item, self.player.currentItem === item else { return }
            DispatchQueue.main.async {
                guard self.player.currentItem === item else { return }
                self.subtitleGroup = group
                self.embeddedSubtitleOptions = group?.options ?? []
                self.rebuildSubtitleOptions()
            }
        }

        asset.loadMediaSelectionGroup(for: .audible) { [weak self, weak item] group, _ in
            guard let self, let item, self.player.currentItem === item else { return }
            DispatchQueue.main.async {
                guard self.player.currentItem === item else { return }
                self.audioGroup = group
                let options = group?.options ?? []
                self.embeddedAudioOptions = options
                self.audioOptions = options.enumerated().map { idx, option in
                    TrackOption(id: "a\(idx)", title: Self.optionTitle(option, fallback: "音轨 \(idx + 1)"))
                }
                // 默认高亮第一轨（系统默认选择）
                self.selectedAudioID = options.isEmpty ? nil : "a0"
            }
        }
    }

    private func rebuildSubtitleOptions() {
        var list: [TrackOption] = embeddedSubtitleOptions.enumerated().map { idx, option in
            TrackOption(id: "e\(idx)", title: Self.optionTitle(option, fallback: "字幕轨 \(idx + 1)"))
        }
        list.append(contentsOf: externalCandidates.map { url in
            TrackOption(id: "x:" + url.path, title: url.lastPathComponent)
        })
        subtitleOptions = list
    }

    private static func optionTitle(_ option: AVMediaSelectionOption, fallback: String) -> String {
        if !option.displayName.isEmpty { return option.displayName }
        if let tag = option.extendedLanguageTag, !tag.isEmpty { return tag }
        if let identifier = option.locale?.identifier, !identifier.isEmpty { return identifier }
        return fallback
    }

    /// 播放页注入同目录外部字幕候选文件；存在与视频同名的字幕时自动启用。
    func setExternalSubtitleCandidates(_ urls: [URL], videoName: String?) {
        externalCandidates = urls
        rebuildSubtitleOptions()
        guard selectedSubtitleID == nil, let videoName else { return }
        let base = (videoName as NSString).deletingPathExtension.lowercased()
        if let match = urls.first(where: {
            $0.deletingPathExtension().lastPathComponent.lowercased() == base
        }) {
            selectSubtitle(id: "x:" + match.path)
        }
    }

    /// 选择字幕；nil 关闭。内嵌走 AVPlayerItem 的异步轨道选择 API，外部文件解析后叠加渲染。
    func selectSubtitle(id: String?) {
        activeExternalCues = []
        subtitleText = nil
        if let id, id.hasPrefix("x:") {
            deselectEmbeddedSubtitles()
            selectedSubtitleID = id
            activateExternalSubtitle(at: URL(fileURLWithPath: String(id.dropFirst(2))))
            return
        }
        if let id, id.hasPrefix("e"), let index = Int(id.dropFirst()),
           index < embeddedSubtitleOptions.count, let group = subtitleGroup {
            let option = embeddedSubtitleOptions[index]
            Task { [weak self] in
                guard let item = self?.player.currentItem else { return }
                try? await item.selectMediaOption(option, inMediaSelectionGroup: group)
            }
            selectedSubtitleID = id
            return
        }
        deselectEmbeddedSubtitles()
        selectedSubtitleID = nil
    }

    /// 关闭内嵌字幕（该轨道组不选择任何选项）。
    private func deselectEmbeddedSubtitles() {
        guard let group = subtitleGroup else { return }
        Task { [weak self] in
            guard let item = self?.player.currentItem else { return }
            try? await item.selectMediaOption(nil, inMediaSelectionGroup: group)
        }
    }

    /// 切换音轨（仅内嵌音轨；nil 恢复默认第一轨）。
    func selectAudio(id: String?) {
        guard !embeddedAudioOptions.isEmpty, let group = audioGroup else { return }
        var index = 0
        if let id, let parsed = Int(id.dropFirst()), parsed < embeddedAudioOptions.count {
            index = parsed
        }
        let option = embeddedAudioOptions[index]
        Task { [weak self] in
            guard let item = self?.player.currentItem else { return }
            try? await item.selectMediaOption(option, inMediaSelectionGroup: group)
        }
        selectedAudioID = "a\(index)"
    }

    private func activateExternalSubtitle(at url: URL) {
        externalLoadToken += 1
        let token = externalLoadToken
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let cues = SubtitleManager.parse(fileURL: url)
            DispatchQueue.main.async {
                guard let self, self.externalLoadToken == token else { return }
                self.activeExternalCues = cues
                self.subtitleText = cues.isEmpty
                    ? nil
                    : SubtitleManager.text(at: self.currentTime, in: cues)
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
        isBuffering = false
        player.replaceCurrentItem(with: nil)
    }
}
