import SwiftUI
import AVFoundation
import Combine
import UIKit
import QuartzCore

/// 全屏播放器页面（参考主流本地播放器的分组思路，但使用自己的玻璃胶囊语言）。
/// - 顶部：返回、标题/大小、锁定
/// - 底部：进度条（当前时间 + 拖动 + 总时长），下方操作区分三组：
///   横屏 = 左工具胶囊（复位/锁定/选集）｜ 播放集群（快退10 · 播放/暂停 · 快进10）｜ 右工具胶囊（倍速/比例/横竖屏/画中画）
///   竖屏 = 播放集群居中一行 + 七项工具等分胶囊栏
/// - 遮罩为整屏铺满的顶/底渐变；隐藏控制层后只在屏幕顶部角落显示剩余/总时长与当前时间。
/// - 不提供画面旋转；返回只退出播放，不进画中画；播放时回到桌面自动进画中画。
struct PlayerScreen: View {
    let item: VideoItem
    let onExit: () -> Void

    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var library: VideoLibrary
    @EnvironmentObject private var progress: PlaybackProgressStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss

    @StateObject private var model = PlayerViewModel()
    @ObservedObject private var pip = PiPManager.shared

    @State private var currentItem: VideoItem
    @State private var transformState: PlayerTransform.State
    @State private var interactionStart: PlayerTransform.State = PlayerTransform.State()
    @State private var surface = PlayerSurfaceHandle()

    @State private var panBaseline: CGFloat = 0
    @State private var hudText: String?
    @State private var hudIcon: String = "sun.max.fill"
    @State private var hudProgress: CGFloat?
    @State private var hudToken = 0
    @State private var hideToken = 0
    @State private var pipToken = 0

    @State private var clockNow = Date()
    @State private var showSpeedMenu = false
    @State private var showDecoderMenu = false
    @State private var showSubtitleMenu = false
    @State private var showEpisodes = false
    @State private var isLandscape = false
    @State private var lastSavedTime: Double = -100
    /// 已播放到结尾（非循环模式）：显示「重新播放」浮层
    @State private var playbackFinished = false
    @State private var tempURL: URL?
    /// 用户是否手动切换过横竖屏：手动后不再被宽高比自动识别覆盖
    @State private var didManualOrientation = false
    /// 是否已按宽高比自动定向过当前视频
    @State private var didAutoOrient = false
    /// 长按倍速：记录按下前的倍速，松开时恢复
    @State private var speedBeforeLongPress: Double = 1.0
    @State private var isLongPressSpeed = false

    /// 状态栏是否可见由独立状态驱动：控制层淡出完成后再显示状态栏，
    /// 避免「控制层消失」与「状态栏出现」同帧发生导致安全区跳变、画面闪一下。
    @State private var statusBarVisible = false

    /// 状态栏的目标状态：仅竖屏、设置开启、控制层隐藏且未锁定时显示
    private var shouldShowSystemStatusBar: Bool {
        guard !model.showControls, !model.isLocked else { return false }
        return settings.showStatusBarInPortrait && !isLandscape
    }

    private var showSystemStatusBar: Bool { statusBarVisible }

    /// 是否显示角落时间信息：竖屏显示状态栏时不显示；竖屏关闭状态栏时显示；横屏隐藏控制层后仍显示
    private var showTimeInfo: Bool {
        if !isLandscape { return !settings.showStatusBarInPortrait }
        return true
    }

    /// 竖屏且开启状态栏时，控制层隐藏后在屏幕最底部显示一条极细进度条
    private var showThinProgress: Bool {
        guard !model.showControls, !model.isLocked else { return false }
        return !isLandscape && settings.showStatusBarInPortrait
    }

    private var thinProgressBar: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Color.white.opacity(0.22)
                    DS.accent
                        .frame(width: max(0, geo.size.width * progressFraction))
                }
            }
            .frame(height: 2.5)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .ignoresSafeArea(edges: .bottom)
    }

    init(item: VideoItem, onExit: @escaping () -> Void) {
        self.item = item
        self.onExit = onExit
        _currentItem = State(initialValue: item)
        _transformState = State(initialValue: PlayerTransform.load(for: item.id))
    }

    private var episodes: [VideoItem] { library.episodes(for: currentItem) }

    private var currentFill: PlayerTransform.FillMode {
        PlayerTransform.FillMode(rawValue: transformState.fillMode) ?? .aspect
    }

    // MARK: - Body

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            PlayerView(
                player: model.player,
                transform: transformState,
                naturalSize: model.naturalSize,
                surface: surface,
                isInteractionEnabled: !model.isLocked,
                onTap: { toggleControls() },
                onDoubleTap: { point in handleDoubleTap(at: point) },
                onPanBegan: { axis in beginPan(axis) },
                onPanChanged: { axis, delta in changePan(axis, delta) },
                onPanEnded: { _ in scheduleHideControls() },
                onTwoFingerBegan: { beginTwoFinger() },
                onTwoFingerChanged: { scale, translation in changeTwoFinger(scale, translation) },
                onTwoFingerEnded: { endTwoFinger() },
                onSpeedLongPressBegan: {
                    guard !model.isLocked else { return }
                    startLongPressSpeed()
                },
                onSpeedLongPressEnded: {
                    finishLongPressSpeed()
                },
                baselineProvider: { axis in baseline(for: axis) }
            )
            .ignoresSafeArea()

            // 外部字幕叠加层（内嵌字幕由 AVPlayerLayer 原生渲染，不经过这里）
            if let text = model.subtitleText {
                subtitleOverlay(text)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            if let text = hudText {
                HUDView(text: text, icon: hudIcon, progress: hudProgress)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            // 缓冲加载指示：错误面板出现时不再叠加
            if model.isBuffering, model.playbackError == nil {
                VStack(spacing: 10) {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .tint(.white)
                    Text("缓冲中…")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.85))
                }
                .padding(18)
                .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .allowsHitTesting(false)
                .transition(.opacity)
            }

            // 播放失败面板：重试 / 返回
            if let error = model.playbackError {
                playbackErrorPanel(error)
            }

            // 播放结束：重新播放浮层
            if playbackFinished, model.playbackError == nil {
                replayOverlay
                    .transition(.opacity)
            }

            if model.isLocked {
                lockedOverlay
            } else if model.showControls {
                controlsOverlay
                    .transition(.opacity)
            } else if showTimeInfo {
                // 控制层隐藏后：左上角「剩余/总时长」，右上角显示系统当前时间与电量
                hiddenInfoOverlay
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            if showThinProgress {
                thinProgressBar
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .statusBar(hidden: !showSystemStatusBar)
        .persistentSystemOverlays(showSystemStatusBar ? .automatic : .hidden)
        .onAppear(perform: setup)
        .onReceive(Timer.publish(every: 20, on: .main, in: .common).autoconnect()) { _ in
            clockNow = Date()
        }
        .onDisappear(perform: cleanup)
        .onChange(of: scenePhase) { _, phase in
            handleScenePhase(phase)
        }
        .onChange(of: model.showControls) { _, _ in refreshStatusBar() }
        .onChange(of: model.isLocked) { _, _ in refreshStatusBar() }
        .onChange(of: isLandscape) { _, _ in refreshStatusBar() }
        .onReceive(model.$currentTime) { time in
            // 拖回中间后自动收起「重新播放」浮层
            if playbackFinished, model.duration > 1, time < model.duration - 1.5 {
                playbackFinished = false
            }
            handleTick(time)
        }
        .onReceive(model.$naturalSize) { size in
            applyAutoOrientation(size)
        }
        .onReceive(NotificationCenter.default.publisher(for: .pipRestoreRequested)) { _ in
            restoreAfterPiP()
        }
        .sheet(isPresented: $showSpeedMenu) { speedSheet }
        .sheet(isPresented: $showDecoderMenu) { decoderSheet }
        .sheet(isPresented: $showSubtitleMenu) { subtitleSheet }
        .sheet(isPresented: $showEpisodes) {
            EpisodeSheet(current: currentItem, episodes: episodes) { newItem in
                switchEpisode(to: newItem)
            }
        }
    }

    // MARK: - 手势处理（单指：点击/双击/亮度/音量/进度；双指：缩放+平移）

    private func baseline(for axis: PanAxis) -> CGFloat {
        switch axis {
        case .brightness: return SystemBrightness.current
        case .volume: return CGFloat(SystemVolume.shared.current)
        case .seek: return model.currentTime
        }
    }

    private func beginPan(_ axis: PanAxis) {
        panBaseline = baseline(for: axis)
        switch axis {
        case .brightness:
            flashHUD("亮度", icon: "sun.max.fill", progress: panBaseline)
        case .volume:
            flashHUD("音量", icon: "speaker.wave.3.fill", progress: panBaseline)
        case .seek:
            let frac = model.duration > 0 ? CGFloat(model.currentTime / model.duration) : 0
            flashHUD("\(formatTime(model.currentTime)) / \(formatTime(model.duration))",
                     icon: "arrow.left.and.right", progress: frac, autoHide: 2.0)
        }
    }

    private func changePan(_ axis: PanAxis, _ delta: CGFloat) {
        switch axis {
        case .brightness:
            let value = min(1, max(0.02, panBaseline + delta))
            SystemBrightness.set(value)
            flashHUD("亮度", icon: "sun.max.fill", progress: value, autoHide: 1.2)
        case .volume:
            let value = min(1, max(0, panBaseline + delta))
            SystemVolume.shared.set(Float(value))
            flashHUD("音量", icon: "speaker.wave.3.fill", progress: value, autoHide: 1.2)
        case .seek:
            guard model.duration > 0 else { return }
            let target = min(model.duration, max(0, panBaseline + delta * CGFloat(model.duration)))
            model.seek(to: target)
            flashHUD("\(formatTime(target)) / \(formatTime(model.duration))",
                     icon: "arrow.left.and.right",
                     progress: CGFloat(target / model.duration), autoHide: 1.2)
        }
    }

    private func beginTwoFinger() {
        interactionStart = transformState
        flashHUD("缩放 \(formatZoom(transformState.zoom))x", icon: "arrow.up.left.and.arrow.down.right", autoHide: 1.2)
    }

    private func changeTwoFinger(_ scale: CGFloat, _ translation: CGPoint) {
        var next = transformState
        next.zoom = min(5.0, max(0.5, interactionStart.zoom * scale))
        if next.fill == .aspectFill {
            // 裁剪模式不允许缩到 1 以下，否则画面无法铺满屏幕会露出黑边
            next.zoom = max(1.0, next.zoom)
        }
        next.offsetX = interactionStart.offsetX + translation.x
        next.offsetY = interactionStart.offsetY + translation.y
        // 裁剪模式限制平移范围：字幕可以被拖出来，但画面始终铺满屏幕
        if let bounds = surface.view?.bounds {
            let limits = PlayerTransform.panLimits(state: next, bounds: bounds.size, naturalSize: model.naturalSize)
            next.offsetX = min(max(next.offsetX, -limits.x), limits.x)
            next.offsetY = min(max(next.offsetY, -limits.y), limits.y)
        }
        transformState = next
    }

    private func endTwoFinger() {
        saveTransform()
        flashHUD("缩放 \(formatZoom(transformState.zoom))x", icon: "arrow.up.left.and.arrow.down.right", progress: nil, autoHide: 1.0)
        scheduleHideControls()
    }

    /// 双击分区（VLC / nPlayer / Infuse 通行交互）：左 1/3 快退 10 秒、右 1/3 快进 10 秒、中间播放/暂停。
    private func handleDoubleTap(at point: CGPoint) {
        guard !model.isLocked else { return }
        let width = max(surface.view?.bounds.width ?? 1, 1)
        let ratio = point.x / width
        if ratio < 0.35 {
            model.skip(-10)
            flashHUD("快退 10 秒", icon: "gobackward.10", autoHide: 0.9)
        } else if ratio > 0.65 {
            model.skip(10)
            flashHUD("快进 10 秒", icon: "goforward.10", autoHide: 0.9)
        } else {
            playbackFinished = false
            model.togglePlay()
            flashHUD(model.isPlaying ? "播放" : "暂停",
                     icon: model.isPlaying ? "play.fill" : "pause.fill", autoHide: 0.8)
        }
        scheduleHideControls()
    }

    // MARK: - 控制层

    /// 控制层 = 整屏铺满的顶/底渐变遮罩 + 安全区内的顶部栏/底部操作区。
    /// 遮罩单独作为一层并 ignoresSafeArea，避免被刘海 / Home 指示条的安全区裁成中间一块、两边留空。
    private var controlsOverlay: some View {
        ZStack {
            VStack(spacing: 0) {
                LinearGradient(
                    colors: [Color.black.opacity(0.84), Color.black.opacity(0.42), Color.black.opacity(0)],
                    startPoint: .top, endPoint: .bottom
                )
                .frame(height: 140)
                Spacer(minLength: 0)
                LinearGradient(
                    colors: [Color.black.opacity(0), Color.black.opacity(0.54), Color.black.opacity(0.88)],
                    startPoint: .top, endPoint: .bottom
                )
                .frame(height: 204)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .ignoresSafeArea()
            .allowsHitTesting(false)

            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 0)
                bottomPanel
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button { exitPlayer() } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 40, height: 40)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay { Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6) }
            }
            .accessibilityLabel("返回")

            VStack(alignment: .leading, spacing: 2) {
                Text(currentItem.displayName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(currentItem.isEncrypted ? "私密视频 · \(formatTime(model.duration))" : "\(currentItem.formattedSize) · \(formatTime(model.duration))")
                    .font(.caption2)
                    .monospacedDigit()
                    .opacity(0.78)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 20)
    }

    /// 底部操作区按钮分三组，用玻璃胶囊把「工具」与「播放控制」明确分开：
    /// - 横屏：左侧工具胶囊（复位 / 锁定 / 选集）｜ 中间播放集群（快退10 · 播放暂停 · 快进10）｜ 右侧工具胶囊（倍速 / 比例 / 横竖屏 / 画中画）
    /// - 竖屏：播放集群单独居中一行，工具胶囊作为一条等分底部栏
    private var landscapeToolRow: some View {
        HStack(spacing: 0) {
            toolCapsule(leftTools)
            Spacer(minLength: 8)
            transportCluster
            Spacer(minLength: 8)
            toolCapsule(rightTools)
        }
    }

    private var portraitToolRow: some View {
        VStack(spacing: 14) {
            transportCluster
            toolCapsule(leftTools + rightTools, expand: true)
        }
    }

    /// 工具胶囊：半透明毛玻璃底 + 细描边，与顶部圆形按钮同一套视觉语言。
    private func toolCapsule(_ tools: [PlayerTool], expand: Bool = false) -> some View {
        HStack(spacing: 0) {
            ForEach(tools.indices, id: \.self) { index in
                let tool = tools[index]
                PlayerToolButton(
                    icon: tool.icon,
                    title: tool.title,
                    tint: tool.tint,
                    expand: expand,
                    action: tool.action
                )
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay { Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.6) }
    }

    // MARK: 工具按钮（左侧：画面/会话管理；右侧：播放设置）

    private var leftTools: [PlayerTool] {
        [
            PlayerTool(icon: model.isLocked ? "lock.fill" : "lock.open", title: "锁定") { lockScreen() },
            PlayerTool(icon: "arrow.counterclockwise", title: "复位") { resetTransform() },
            PlayerTool(icon: "list.bullet", title: "选集") { showEpisodes = true }
        ]
    }

    private var rightTools: [PlayerTool] {
        [
            PlayerTool(icon: "speedometer", title: "\(formatSpeed(model.speed))x") { showSpeedMenu = true },
            PlayerTool(icon: "cpu", title: settings.decoderMode.shortTitle) { showDecoderMenu = true },
            PlayerTool(icon: "captions.bubble", title: "字幕", tint: model.hasActiveSubtitle ? DS.accent : .white) {
                showSubtitleMenu = true
            },
            PlayerTool(icon: currentFill.icon, title: currentFill.shortTitle) { cycleFillMode() },
            PlayerTool(
                icon: isLandscape ? "rectangle.portrait.rotate" : "rectangle.landscape.rotate",
                title: isLandscape ? "竖屏" : "横屏"
            ) { toggleOrientation() },
            PlayerTool(icon: "pip.enter", title: "画中画", tint: pip.isActive ? DS.accent : .white) {
                enterPiPManually()
            }
        ]
    }

    /// 中间播放集群：快退 10s · 播放/暂停（长按倍速）· 快进 10s。
    private var transportCluster: some View {
        HStack(spacing: 16) {
            skipButton(icon: "gobackward.10", label: "快退 10 秒") {
                model.skip(-10)
                flashHUD("快退 10 秒", icon: "gobackward.10")
                scheduleHideControls()
            }
            playPauseButton
            skipButton(icon: "goforward.10", label: "快进 10 秒") {
                model.skip(10)
                flashHUD("快进 10 秒", icon: "goforward.10")
                scheduleHideControls()
            }
        }
    }

    private func skipButton(icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 46, height: 46)
                .background(Color.white.opacity(0.10), in: Circle())
                .overlay { Circle().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.6) }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// 播放/暂停键：单击切换播放；长按临时倍速并给出明显 UI 反馈。
    /// 手势由 UIKit 触摸层独立处理（定时器判定长按），彻底避免 SwiftUI Tap/LongPress 手势互相抢占。
    private var playPauseButton: some View {
        ZStack {
            Image(systemName: isLongPressSpeed ? "forward.fill" : (model.isPlaying ? "pause.fill" : "play.fill"))
                .font(.system(size: 24, weight: .bold))
                .offset(x: (!isLongPressSpeed && !model.isPlaying) ? 2 : 0)
            if isLongPressSpeed {
                Text("\(formatSpeed(settings.longPressSpeed))x")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(DS.accent, in: Capsule())
                    .offset(x: 19, y: -19)
            }
        }
        .frame(width: 56, height: 56)
        .background(isLongPressSpeed ? DS.accent.opacity(0.35) : Color.white.opacity(0.16), in: Circle())
        .overlay {
            Circle().strokeBorder(
                isLongPressSpeed ? DS.accent : Color.white.opacity(0.4),
                lineWidth: isLongPressSpeed ? 2.5 : 1
            )
        }
        .scaleEffect(isLongPressSpeed ? 1.18 : 1.0)
        .shadow(color: isLongPressSpeed ? DS.accent.opacity(0.6) : .clear, radius: 10)
        .animation(.easeInOut(duration: 0.12), value: isLongPressSpeed)
        .accessibilityLabel(isLongPressSpeed ? "快播中" : (model.isPlaying ? "暂停" : "播放"))
        .overlay {
            PlayButtonTouchView {
                model.togglePlay()
                scheduleHideControls()
            } onLongPressStart: {
                startLongPressSpeed()
            } onLongPressEnd: {
                finishLongPressSpeed()
            }
            .frame(width: 56, height: 56)
        }
    }

    /// 长按成立：临时以设置倍率播放。
    /// 无论当前是播放、暂停还是缓冲，都直接以目标倍速开始播放，避免状态不同步导致「长按没反应」。
    private func startLongPressSpeed() {
        guard !isLongPressSpeed else { return }
        speedBeforeLongPress = model.speed
        isLongPressSpeed = true
        // 长按期间不自动隐藏控制层（否则控件被移除会中断按压，倍速被提前恢复）
        hideToken += 1
        // 兜底：若存储的倍率异常（≤1x）则按 3x 快播，避免「长按了但看不出变化」
        let target = settings.longPressSpeed > 1.05 ? settings.longPressSpeed : 3.0
        model.playAtSpeed(target)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        flashHUD("\(formatSpeed(target))x 快播（松开恢复）", icon: "forward.fill", autoHide: 6.0)
    }

    /// 松手：结束长按倍速并恢复原速。
    private func finishLongPressSpeed() {
        guard isLongPressSpeed else { return }
        model.setSpeed(speedBeforeLongPress)
        isLongPressSpeed = false
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        flashHUD("已恢复 \(formatSpeed(model.speed))x", icon: "speedometer", autoHide: 0.9)
        scheduleHideControls()
    }

    /// 退出/切集时若仍处于长按倍速状态，恢复原速，避免残留 3x。
    private func restoreLongPressSpeed() {
        if isLongPressSpeed {
            model.setSpeed(speedBeforeLongPress)
            isLongPressSpeed = false
        }
    }

    /// 控制层隐藏后的时间信息层：左上角「-剩余 / 总时长」，右上角当前播放时间。
    /// 不带任何说明文字，直接贴在屏幕顶部角落（横屏时顶部安全区为 0，文字紧贴顶边）。
    private var hiddenInfoOverlay: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                Text("\(formatTime(remainingTime)) / \(formatTime(model.duration))")
                    .monospacedDigit()
                Spacer(minLength: 0)
                Text("\(clockText(clockNow)) · \(batteryText)")
                    .monospacedDigit()
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white.opacity(0.95))
            .shadow(color: .black.opacity(0.85), radius: 3, y: 1)
            .padding(.horizontal, 18)
            .padding(.top, 6)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var remainingTime: Double {
        max(0, model.duration - model.currentTime)
    }

    private func clockText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    private var batteryText: String {
        let level = UIDevice.current.batteryLevel
        guard level >= 0 else { return "--%" }
        return "\(Int((level * 100).rounded()))%"
    }

    private var progressFraction: CGFloat {
        guard model.duration > 0 else { return 0 }
        return CGFloat(min(1, max(0, model.currentTime / model.duration)))
    }

    private var bottomPanel: some View {
        VStack(spacing: 16) {
            // 进度条：当前时间 + 拖动 + 总时长
            HStack(spacing: 10) {
                Text(formatTime(model.currentTime))
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .frame(minWidth: 44, alignment: .leading)
                Slider(
                    value: Binding(
                        get: { min(max(model.currentTime, 0), max(model.duration, 1)) },
                        set: { newValue in model.seek(to: newValue) }
                    ),
                    in: 0...max(model.duration, 1),
                    onEditingChanged: { editing in
                        if !editing { scheduleHideControls() }
                    }
                )
                .tint(DS.accent)
                Text(formatTime(model.duration))
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.78))
                    .frame(minWidth: 44, alignment: .trailing)
            }

            // 操作区：横屏单行三段式，竖屏上下两行
            if isLandscape {
                landscapeToolRow
            } else {
                portraitToolRow
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
        .padding(.top, 4)
        .padding(.bottom, 10)
    }

    private var lockedOverlay: some View {
        VStack {
            Spacer()
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    model.isLocked = false
                    model.showControls = true
                }
                scheduleHideControls()
            } label: {
                Image(systemName: "lock.fill")
                    .font(.title2)
                    .foregroundStyle(.white)
                    .padding(16)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay {
                        Circle().strokeBorder(Color.white.opacity(0.2), lineWidth: 0.5)
                    }
            }
            .padding(.bottom, 44)
        }
    }

    // MARK: - 播放页按钮动作

    private func lockScreen() {
        restoreLongPressSpeed()
        withAnimation(.easeInOut(duration: 0.18)) {
            model.isLocked = true
            model.showControls = false
        }
    }

    private func cycleFillMode() {
        let next = currentFill.next
        transformState.fill = next
        // 切换画面比例后，缩放 / 平移自动复位，避免沿用上一种模式的裁剪位置
        transformState.zoom = 1.0
        transformState.offsetX = 0
        transformState.offsetY = 0
        interactionStart = transformState
        surface.view?.apply(transformState, naturalSize: model.naturalSize)
        saveTransform()
        flashHUD("画面：\(next.title)", icon: next.icon)
        scheduleHideControls()
    }

    /// 仅横屏 / 竖屏切换（不提供画面旋转）。
    private func toggleOrientation() {
        let target: UIInterfaceOrientation = isLandscape ? .portrait : .landscapeRight
        OrientationControl.lock(target)
        isLandscape = (target != .portrait)
        didManualOrientation = true
        didAutoOrient = true
        flashHUD(isLandscape ? "横屏" : "竖屏",
                 icon: isLandscape ? "rectangle.landscape.rotate" : "rectangle.portrait.rotate")
        scheduleHideControls()
    }

    /// 依据视频宽高比自动选择横屏 / 竖屏（用户手动切换后不再覆盖）。
    private func applyAutoOrientation(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        guard !didManualOrientation, !didAutoOrient else { return }
        didAutoOrient = true
        let shouldLandscape = size.width > size.height
        let target: UIInterfaceOrientation = shouldLandscape ? .landscapeRight : .portrait
        OrientationControl.lock(target)
        isLandscape = shouldLandscape
        flashHUD(shouldLandscape ? "已按视频比例切换横屏" : "已按视频比例切换竖屏",
                 icon: shouldLandscape ? "rectangle.landscape.rotate" : "rectangle.portrait.rotate")
    }

    private func resetTransform() {
        transformState = PlayerTransform.State()
        surface.view?.apply(transformState)
        saveTransform()
        flashHUD("画面已复位", icon: "arrow.counterclockwise")
        scheduleHideControls()
    }

    private func enterPiPManually() {
        guard pip.isSupported else {
            flashHUD("此设备不支持画中画", icon: "pip.exit")
            return
        }
        if pip.isActive {
            flashHUD("画中画已开启", icon: "pip.enter")
            return
        }
        ensurePiPAttached()
        pip.start(restoreItem: currentItem, pauseOnFailure: false)
        saveProgressNow()
        saveTransform()
        restoreLongPressSpeed()
        // 启动是异步的：等系统回调后再退页。失败则留在播放页提示，避免画面直接消失。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            guard pip.isActiveOrPending else {
                flashHUD("画中画启动失败，请重试", icon: "pip.exit", autoHide: 2.0)
                return
            }
            // 小窗为竖屏形态：退页前先把界面锁回竖屏，否则列表页会停在横屏。
            OrientationControl.lock(.portrait)
            isLandscape = false
            onExit()
            dismiss()
        }
    }

    // MARK: - 播放进度

    private func handleTick(_ time: Double) {
        // 私密视频不写入「继续播放」进度；每个视频按稳定唯一 ID 区分
        guard !currentItem.isEncrypted else { return }
        guard settings.rememberProgress, model.duration > 1, time >= 1 else { return }
        guard abs(time - lastSavedTime) >= 1.5 else { return }
        guard time < model.duration - 2.0 else { return }
        lastSavedTime = time
        progress.update(id: currentItem.id, time: time, duration: model.duration,
                        name: currentItem.name, sourceKey: currentItem.source.key)
    }

    private func saveProgressNow() {
        let t = model.currentTime
        let d = model.duration
        guard d > 1, t.isFinite, d.isFinite else { return }
        guard !currentItem.isEncrypted else { return }
        if settings.rememberProgress, t >= 1, t < d - 2.0 {
            progress.update(id: currentItem.id, time: t, duration: d,
                            name: currentItem.name, sourceKey: currentItem.source.key)
            lastSavedTime = t
        }
    }

    private func saveTransform() {
        PlayerTransform.save(transformState, for: currentItem.id)
    }

    // MARK: - HUD / 控制层自动隐藏

    /// 控制层显隐、锁定、横竖屏变化后同步状态栏：隐藏时延迟一小段（等控制层淡出）再显示，
    /// 显示时立即隐藏，避免两段动画同帧抢布局造成闪跳。
    private func refreshStatusBar() {
        guard shouldShowSystemStatusBar else {
            statusBarVisible = false
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) {
            guard shouldShowSystemStatusBar else { return }
            statusBarVisible = true
        }
    }

    private func flashHUD(_ text: String, icon: String, progress: CGFloat? = nil, autoHide: Double = 1.0) {
        hudToken += 1
        let token = hudToken
        withAnimation(.easeInOut(duration: 0.12)) {
            hudText = text
            hudIcon = icon
            hudProgress = progress
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + autoHide) {
            guard hudToken == token else { return }
            withAnimation(.easeInOut(duration: 0.2)) {
                hudText = nil
                hudProgress = nil
            }
        }
    }

    private func toggleControls() {
        guard !model.isLocked else { return }
        withAnimation(.easeInOut(duration: 0.18)) {
            model.showControls.toggle()
        }
        if model.showControls {
            scheduleHideControls()
        } else {
            hideToken += 1
        }
    }

    private func scheduleHideControls() {
        hideToken += 1
        let token = hideToken
        guard settings.autoHideControls else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) {
            guard hideToken == token, !model.isLocked else { return }
            withAnimation(.easeInOut(duration: 0.2)) {
                model.showControls = false
            }
        }
    }

    // MARK: - 生命周期 / 画中画

    private func setup() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        model.decoderMode = settings.decoderMode
        PiPManager.prepareAudioSession()
        IdleTimer.setEnabled(true)   // 播放页保持屏幕常亮
        // 方向已在播放入口按视频宽高比预锁定（避免先竖屏再旋转）；此处只同步 UI 状态，不再回锁当前方向
        isLandscape = OrientationControl.isLockedLandscape
        // 宽高比自动识别：允许覆盖初始方向；手动切换只在当前视频内生效
        didManualOrientation = false
        didAutoOrient = true
        pip.allowsAutoStartInBackground = settings.autoPiPInBackground

        model.progressKey = currentItem.id
        model.loopEnabled = settings.loopPlayback
        model.onReachedEnd = { [weak modelRef = model] in
            guard let modelRef else { return }
            PlaybackProgressStore.shared.remove(id: modelRef.progressKey)
            playbackFinished = true
        }
        loadPlayback(for: currentItem, resumeFromSaved: true, autoPlay: true)
        startPiPAttachPolling(attempts: 30)
        scheduleHideControls()
        refreshStatusBar()
    }

    private func loadPlayback(for item: VideoItem, resumeFromSaved: Bool, autoPlay: Bool, hudMessage: String? = nil) {
        do {
            let url = try library.temporaryPlaybackURL(for: item)
            let old = tempURL
            tempURL = url
            if let old, old != url { library.removeTemporaryFile(old) }
            model.load(url: url)
            playbackFinished = false
            // 同目录外部字幕候选（与视频同名时自动启用）
            model.setExternalSubtitleCandidates(
                library.externalSubtitleURLs(for: item),
                videoName: item.name
            )
            model.setSpeed(settings.defaultSpeed)
            if resumeFromSaved, settings.rememberProgress {
                let saved = progress.time(for: item.id)
                if saved > 1 { model.seek(to: saved) }
            }
            if autoPlay { model.play() }
            lastSavedTime = -100
            if let hudMessage {
                flashHUD(hudMessage, icon: "play.fill", autoHide: 1.5)
            }
        } catch {
            flashHUD("打开失败：\(error.localizedDescription)", icon: "exclamationmark.triangle.fill", autoHide: 3.0)
        }
    }

    /// 轮询等待 layer 入窗 + 尺寸就绪 + player 已有 item，再创建画中画控制器。
    private func startPiPAttachPolling(attempts: Int) {
        pipToken += 1
        let token = pipToken
        pollPiPAttach(remaining: attempts, token: token)
    }

    private func pollPiPAttach(remaining: Int, token: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            guard token == pipToken else { return }
            if let view = surface.view,
               view.window != nil,
               view.bounds.width > 1, view.bounds.height > 1,
               let player = view.playerLayer.player,
               player.currentItem != nil {
                pip.attach(playerLayer: view.playerLayer)
                return
            }
            if remaining > 0 {
                pollPiPAttach(remaining: remaining - 1, token: token)
            }
        }
    }

    private func ensurePiPAttached() {
        guard let view = surface.view,
              view.window != nil,
              view.bounds.width > 1, view.bounds.height > 1,
              let player = view.playerLayer.player,
              player.currentItem != nil else { return }
        pip.attach(playerLayer: view.playerLayer)
    }

    private func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .background:
            saveProgressNow()
            saveTransform()
            if settings.autoPiPInBackground, pip.isSupported, model.isPlaying {
                // 回到桌面自动进入画中画；系统自动开启优先，0.35s 后未开启则主动请求
                ensurePiPAttached()
                pip.handleEnterBackground(restoreItem: currentItem, isPlaying: true)
            } else if !pip.isActiveOrPending {
                // 未开启自动画中画或已暂停：切后台直接暂停，避免无画面后台出声
                model.pause()
            }
        case .active:
            restoreAfterPiP()
        case .inactive:
            saveProgressNow()
        @unknown default:
            break
        }
    }

    private func restoreAfterPiP() {
        // 从画中画 / 后台回到播放页：保持缩放、双指偏移、画面填充、亮度、音量、横竖屏与播放位置。
        OrientationControl.relockCurrent()
        isLandscape = OrientationControl.isLandscape()
        let restored = PlayerTransform.load(for: currentItem.id)
        transformState = restored
        interactionStart = restored
        surface.view?.apply(restored)
        PiPManager.prepareAudioSession()
        IdleTimer.setEnabled(true)
        if model.showControls { scheduleHideControls() }
    }

    private func cleanup() {
        pip.cancelPendingBackgroundStart()
        pipToken += 1
        hideToken += 1
        hudToken += 1
        saveProgressNow()
        saveTransform()
        restoreLongPressSpeed()
        if scenePhase != .background, !pip.isActiveOrPending {
            model.stop()
            library.removeTemporaryFile(tempURL)
            tempURL = nil
        }
        IdleTimer.setEnabled(false)   // 离开播放页恢复自动锁屏
    }

    /// 返回：只保存进度并退出播放，不进入画中画。
    private func exitPlayer() {
        saveProgressNow()
        saveTransform()
        restoreLongPressSpeed()
        pip.stop()
        model.stop()
        library.removeTemporaryFile(tempURL)
        tempURL = nil
        OrientationControl.lock(.portrait)
        IdleTimer.setEnabled(false)
        onExit()
        dismiss()
    }

    private func switchEpisode(to newItem: VideoItem) {
        saveProgressNow()
        saveTransform()
        currentItem = newItem
        let restored = PlayerTransform.load(for: newItem.id)
        transformState = restored
        interactionStart = restored
        model.progressKey = newItem.id
        restoreLongPressSpeed()
        // 切集后重新按宽高比识别横竖屏
        didManualOrientation = false
        didAutoOrient = false
        loadPlayback(for: newItem, resumeFromSaved: true, autoPlay: true, hudMessage: "正在播放：\(newItem.displayName)")
    }

    // MARK: - 字幕叠加层 / 错误面板 / 字幕面板

    /// 外部字幕（SRT / VTT）叠加显示：字号可在设置中调整。
    private func subtitleOverlay(_ text: String) -> some View {
        VStack {
            Spacer(minLength: 0)
            Text(text)
                .font(.system(size: CGFloat(settings.subtitleFontSize), weight: .medium))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Color.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .shadow(color: .black.opacity(0.6), radius: 4, y: 1)
                .padding(.horizontal, 28)
                .padding(.bottom, subtitleBottomPadding)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .ignoresSafeArea()
    }

    /// 避开控制层 / 细进度条 / Home 指示条的字幕底部留白。
    private var subtitleBottomPadding: CGFloat {
        if model.isLocked { return isLandscape ? 56 : 84 }
        if model.showControls { return isLandscape ? 128 : 176 }
        return isLandscape ? 36 : 56
    }

    private func playbackErrorPanel(_ message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 34))
                .foregroundStyle(.orange)
            Text("播放失败")
                .font(.headline)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(3)
            HStack(spacing: 12) {
                Button("重试") { retryPlayback() }
                    .buttonStyle(.borderedProminent)
                    .tint(DS.accent)
                Button("返回", role: .cancel) { exitPlayer() }
                    .buttonStyle(.bordered)
            }
            .font(.body.weight(.medium))
            .padding(.top, 4)
        }
        .padding(24)
        .frame(maxWidth: 340)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.6)
        }
        .foregroundStyle(.white)
        .transition(.opacity)
    }

    private func retryPlayback() {
        loadPlayback(for: currentItem, resumeFromSaved: true, autoPlay: true, hudMessage: "正在重试…")
    }

    /// 播放结束后的「重新播放」浮层。
    private var replayOverlay: some View {
        Button {
            playbackFinished = false
            model.seek(to: 0)
            model.play()
            scheduleHideControls()
        } label: {
            VStack(spacing: 8) {
                Image(systemName: "arrow.counterclockwise.circle.fill")
                    .font(.system(size: 48))
                Text("重新播放")
                    .font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 24)
            .padding(.vertical, 18)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.6)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("重新播放")
    }

    /// 字幕 / 音轨面板：关闭、内嵌字幕轨、外部字幕文件、音轨切换。
    private var subtitleSheet: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                Text("字幕").font(.headline).padding(.top, 14)
                trackRow(title: "关闭", icon: "captions.bubble",
                         selected: model.selectedSubtitleID == nil) {
                    model.selectSubtitle(id: nil)
                }
                ForEach(model.subtitleOptions) { option in
                    trackRow(title: option.title,
                             icon: option.id.hasPrefix("x") ? "doc.text" : "captions.bubble",
                             selected: model.selectedSubtitleID == option.id) {
                        model.selectSubtitle(id: option.id)
                        flashHUD("字幕：\(option.title)", icon: "captions.bubble")
                    }
                }
                if model.subtitleOptions.isEmpty {
                    Text("未找到字幕。支持视频内嵌字幕，以及同目录下的 .srt / .vtt 字幕文件（与视频同名时自动启用）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                }

                if model.audioOptions.count > 1 {
                    Text("音轨").font(.headline).padding(.top, 16)
                    ForEach(model.audioOptions) { option in
                        trackRow(title: option.title, icon: "waveform",
                                 selected: model.selectedAudioID == option.id) {
                            model.selectAudio(id: option.id)
                            flashHUD("音轨：\(option.title)", icon: "waveform")
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .presentationDetents([.medium, .large])
    }

    private func trackRow(title: String, icon: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .frame(width: 22)
                    .foregroundStyle(selected ? DS.accent : .primary)
                Text(title)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if selected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(DS.accent)
                }
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 解码器面板

    private var decoderSheet: some View {
        VStack(spacing: 10) {
            Text("解码器").font(.headline).padding(.top, 8)
            ForEach(DecoderMode.allCases) { mode in
                Button {
                    showDecoderMenu = false
                    guard mode != settings.decoderMode else { return }
                    settings.decoderMode = mode
                    model.decoderMode = mode
                    let wasPlaying = model.isPlaying
                    loadPlayback(for: currentItem, resumeFromSaved: true, autoPlay: wasPlaying,
                                 hudMessage: "已切换解码器：\(mode.title)")
                } label: {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(mode.title)
                            Text(mode.detail)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        if settings.decoderMode == mode {
                            Image(systemName: "checkmark").foregroundStyle(DS.accent)
                        }
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .presentationDetents([.medium])
    }

    // MARK: - 倍速面板

    private var speedSheet: some View {
        VStack(spacing: 10) {
            Text("播放倍速").font(.headline).padding(.top, 8)
            ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0], id: \.self) { value in
                Button {
                    model.setSpeed(value)
                    showSpeedMenu = false
                    flashHUD("倍速 \(formatSpeed(value))x", icon: "speedometer")
                } label: {
                    HStack {
                        Text(formatSpeed(value) + "x")
                        Spacer()
                        if abs(model.speed - value) < 0.01 {
                            Image(systemName: "checkmark").foregroundStyle(DS.accent)
                        }
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .presentationDetents([.medium])
    }

    // MARK: - 格式化

    private func formatTime(_ seconds: Double) -> String {
        formatClock(seconds)
    }

    private func formatSpeed(_ value: Double) -> String {
        if value == value.rounded() { return "\(Int(value))" }
        return String(format: "%.2f", value).replacingOccurrences(of: "0$", with: "", options: .regularExpression)
    }

    private func formatZoom(_ value: CGFloat) -> String {
        String(format: "%.2f", Double(value))
    }
}

// MARK: - 子组件

/// 底部工具胶囊里的一个按钮描述。
private struct PlayerTool {
    let icon: String
    let title: String
    var tint: Color = .white
    let action: () -> Void
}

/// 播放页工具按钮：图标 + 小字标题，放在玻璃胶囊里；expand=true 时在胶囊内等分占满。
private struct PlayerToolButton: View {
    let icon: String
    var title: String? = nil
    var tint: Color = .white
    var expand: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .semibold))
                    .frame(height: 20)
                if let title {
                    Text(title)
                        .font(.system(size: 10, weight: .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .opacity(0.86)
                }
            }
            .foregroundStyle(tint)
            .frame(minWidth: 34, maxWidth: expand ? .infinity : nil)
            .frame(height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title ?? icon)
    }
}

/// 居中 HUD（亮度 / 音量 / 进度 / 缩放 / 状态提示）
private struct HUDView: View {
    let text: String
    let icon: String
    let progress: CGFloat?

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 30, weight: .semibold))
            Text(text)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
            if let progress {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.25))
                        Capsule().fill(Color.white)
                            .frame(width: max(0, geo.size.width * min(1, max(0, progress))))
                    }
                }
                .frame(width: 170, height: 5)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
        .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .foregroundStyle(.white)
    }
}


// MARK: - 播放/暂停键的 UIKit 触摸层

/// 透明 UIButton + UILongPressGestureRecognizer：
/// - 轻点：touchUpInside → onTap（切换播放/暂停）
/// - 长按 0.30s：手势识别器 .began → onLongPressStart；松手/取消 .ended/.cancelled → onLongPressEnd
/// 识别器挂在持久的 UIView 上，SwiftUI 因倍速状态刷新界面时不会打断手势，比手动定时器可靠。
private struct PlayButtonTouchView: UIViewRepresentable {
    let onTap: () -> Void
    let onLongPressStart: () -> Void
    let onLongPressEnd: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .custom)
        button.backgroundColor = .clear
        button.isExclusiveTouch = true
        button.addTarget(context.coordinator, action: #selector(Coordinator.handleTap), for: .touchUpInside)
        let longPress = UILongPressGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleLongPress(_:))
        )
        longPress.minimumPressDuration = 0.30
        longPress.allowableMovement = 24
        button.addGestureRecognizer(longPress)
        return button
    }

    func updateUIView(_ uiView: UIButton, context: Context) {
        context.coordinator.parent = self
    }

    static func dismantleUIView(_ uiView: UIButton, coordinator: Coordinator) {
        // 控件被移除（自动隐藏/退出播放页）时兜底恢复原速
        coordinator.finishIfNeeded()
    }

    final class Coordinator: NSObject {
        var parent: PlayButtonTouchView
        private var longPressActive = false
        private var suppressTapUntil: CFTimeInterval = 0

        init(_ parent: PlayButtonTouchView) { self.parent = parent }

        @objc func handleTap() {
            if longPressActive { return }
            if CACurrentMediaTime() < suppressTapUntil { return }
            parent.onTap()
        }

        @objc func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
            switch recognizer.state {
            case .began:
                guard !longPressActive else { return }
                longPressActive = true
                parent.onLongPressStart()
            case .ended, .cancelled, .failed:
                finishIfNeeded()
            default:
                break
            }
        }

        func finishIfNeeded() {
            guard longPressActive else { return }
            longPressActive = false
            suppressTapUntil = CACurrentMediaTime() + 0.35
            parent.onLongPressEnd()
        }
    }
}
