import SwiftUI
import AVFoundation
import Combine
import UIKit

/// 全屏播放器页面（布局参考 MX Player）。
/// - 顶部：返回、标题/大小、锁定
/// - 中部：快退 10s、播放/暂停、快进 10s
/// - 底部玻璃栏：进度条（当前时间 + 拖动 + 总时长），下方一排直接操作按钮：
///   倍速、选集、画面填充、横屏/竖屏、画中画、复位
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

    @State private var showSpeedMenu = false
    @State private var showEpisodes = false
    @State private var isLandscape = false
    @State private var lastSavedTime: Double = -100
    @State private var tempURL: URL?
    /// 用户是否手动切换过横竖屏：手动后不再被宽高比自动识别覆盖
    @State private var didManualOrientation = false
    /// 是否已按宽高比自动定向过当前视频
    @State private var didAutoOrient = false
    /// 长按倍速：记录按下前的倍速，松开时恢复
    @State private var speedBeforeLongPress: Double = 1.0
    @State private var isLongPressSpeed = false
    /// 本次点击由长按触发：避免长按松手后又误切换播放/暂停
    @State private var didTriggerLongPress = false

    /// 是否显示系统状态栏：设置开启且控制层隐藏且未锁定时显示
    private var showSystemStatusBar: Bool {
        settings.showMiniStatusBar && !model.showControls && !model.isLocked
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
                surface: surface,
                isInteractionEnabled: !model.isLocked,
                onTap: { toggleControls() },
                onDoubleTap: { handleDoubleTap() },
                onPanBegan: { axis in beginPan(axis) },
                onPanChanged: { axis, delta in changePan(axis, delta) },
                onPanEnded: { _ in scheduleHideControls() },
                onTwoFingerBegan: { beginTwoFinger() },
                onTwoFingerChanged: { scale, translation in changeTwoFinger(scale, translation) },
                onTwoFingerEnded: { endTwoFinger() },
                baselineProvider: { axis in baseline(for: axis) }
            )
            .ignoresSafeArea()

            if let text = hudText {
                HUDView(text: text, icon: hudIcon, progress: hudProgress)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            if model.isLocked {
                lockedOverlay
            } else if model.showControls {
                controlsOverlay
                    .transition(.opacity)
            } else if settings.showMiniStatusBar {
                // 控制层隐藏后：顶部保留精简进度条 + 系统状态栏（电池/时间）
                miniStatusBar
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .statusBar(hidden: !showSystemStatusBar)
        .persistentSystemOverlays(showSystemStatusBar ? .automatic : .hidden)
        .onAppear(perform: setup)
        .onDisappear(perform: cleanup)
        .onChange(of: scenePhase) { _, phase in
            handleScenePhase(phase)
        }
        .onReceive(model.$currentTime) { time in
            handleTick(time)
        }
        .onReceive(model.$naturalSize) { size in
            applyAutoOrientation(size)
        }
        .onReceive(NotificationCenter.default.publisher(for: .pipRestoreRequested)) { _ in
            restoreAfterPiP()
        }
        .sheet(isPresented: $showSpeedMenu) { speedSheet }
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
        transformState.zoom = min(5.0, max(0.5, interactionStart.zoom * scale))
        transformState.offsetX = interactionStart.offsetX + translation.x
        transformState.offsetY = interactionStart.offsetY + translation.y
    }

    private func endTwoFinger() {
        saveTransform()
        flashHUD("缩放 \(formatZoom(transformState.zoom))x", icon: "arrow.up.left.and.arrow.down.right", progress: nil, autoHide: 1.0)
        scheduleHideControls()
    }

    private func handleDoubleTap() {
        guard !model.isLocked else { return }
        model.togglePlay()
        flashHUD(model.isPlaying ? "播放" : "暂停", icon: model.isPlaying ? "play.fill" : "pause.fill", autoHide: 0.8)
    }

    // MARK: - 控制层（MX Player 布局）

    private var controlsOverlay: some View {
        VStack(spacing: 0) {
            topBar
            Spacer(minLength: 0)
            bottomPanel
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
            Button { lockScreen() } label: {
                Image(systemName: "lock.open")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 40, height: 40)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay { Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6) }
            }
            .accessibilityLabel("锁定控制层")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 24)
        .background {
            LinearGradient(
                colors: [Color.black.opacity(0.78), Color.black.opacity(0.0)],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)
        }
    }

    /// 屏幕下方的播放控制（MX Player 风格）：快退 / 播放暂停（长按倍速）/ 快进
    private var transportControls: some View {
        HStack(spacing: 44) {
            Button {
                model.skip(-10)
                flashHUD("快退 10 秒", icon: "gobackward.10")
                scheduleHideControls()
            } label: {
                Image(systemName: "gobackward.10")
                    .font(.system(size: 24, weight: .semibold))
                    .frame(width: 50, height: 50)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay { Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.6) }
            }

            // 单击播放/暂停；长按临时倍速播放，松开恢复原速
            Button {
                if !didTriggerLongPress {
                    model.togglePlay()
                    scheduleHideControls()
                }
                didTriggerLongPress = false
            } label: {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 26, weight: .bold))
                    .offset(x: model.isPlaying ? 0 : 2)
                    .frame(width: 64, height: 64)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay {
                        Circle().strokeBorder(
                            isLongPressSpeed ? DS.accent.opacity(0.9) : Color.white.opacity(0.24),
                            lineWidth: isLongPressSpeed ? 2 : 0.8
                        )
                    }
                    .scaleEffect(isLongPressSpeed ? 1.06 : 1.0)
                    .animation(.easeInOut(duration: 0.12), value: isLongPressSpeed)
            }
            .onLongPressGesture(minimumDuration: 0.35, pressing: { pressing in
                if !pressing {
                    // 松手：结束长按倍速（仅在长按真正成立后生效）
                    finishLongPressSpeed()
                }
            }, perform: {
                // 长按成立：进入临时倍速
                startLongPressSpeed()
            })

            Button {
                model.skip(10)
                flashHUD("快进 10 秒", icon: "goforward.10")
                scheduleHideControls()
            } label: {
                Image(systemName: "goforward.10")
                    .font(.system(size: 24, weight: .semibold))
                    .frame(width: 50, height: 50)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay { Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.6) }
            }
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.45), radius: 8, y: 2)
        .padding(.top, 2)
    }

    /// 长按成立：临时以 3x 播放，并标记本次为长按以免松手误触播放/暂停。
    private func startLongPressSpeed() {
        didTriggerLongPress = true
        speedBeforeLongPress = model.speed
        isLongPressSpeed = true
        model.setSpeed(3.0)
        flashHUD("3x 快播（松开恢复）", icon: "forward.fill", autoHide: 6.0)
    }

    /// 松手：结束长按倍速并恢复原速。
    private func finishLongPressSpeed() {
        guard isLongPressSpeed else { return }
        model.setSpeed(speedBeforeLongPress)
        isLongPressSpeed = false
        flashHUD("已恢复 \(formatSpeed(model.speed))x", icon: "speedometer", autoHide: 0.9)
    }

    /// 退出/切集时若仍处于长按倍速状态，恢复原速，避免残留 3x。
    private func restoreLongPressSpeed() {
        if isLongPressSpeed {
            model.setSpeed(speedBeforeLongPress)
            isLongPressSpeed = false
        }
    }

    /// 控制层隐藏后顶部的精简状态条：进度 + 时间（系统状态栏由 showSystemStatusBar 控制显示）
    private var miniStatusBar: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                Text(formatTime(model.currentTime))
                    .font(.caption2.weight(.semibold)).monospacedDigit()
                    .frame(width: 44, alignment: .leading)
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.30))
                        Capsule().fill(DS.accent)
                            .frame(width: max(0, geo.size.width * progressFraction))
                    }
                }
                .frame(height: 3)
                Text(formatTime(model.duration))
                    .font(.caption2.weight(.semibold)).monospacedDigit()
                    .frame(width: 44, alignment: .trailing)
            }
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.6), radius: 3, y: 1)
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
        .padding(.bottom, 10)
        .background {
            LinearGradient(
                colors: [Color.black.opacity(0.62), Color.black.opacity(0.0)],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea(edges: .top)
        }
        .frame(maxWidth: .infinity, alignment: .top)
    }

    private var progressFraction: CGFloat {
        guard model.duration > 0 else { return 0 }
        return CGFloat(min(1, max(0, model.currentTime / model.duration)))
    }

    private var bottomPanel: some View {
        VStack(spacing: 8) {
            // MX Player 布局：播放控制（快退 / 播放暂停 / 快进）置于屏幕下方
            transportControls

            // 进度条：当前时间 + 拖动 + 总时长
            HStack(spacing: 10) {
                Text(formatTime(model.currentTime))
                    .font(.caption2).monospacedDigit()
                    .frame(width: 46, alignment: .leading)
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
                    .font(.caption2).monospacedDigit()
                    .frame(width: 46, alignment: .trailing)
            }

            // MX Player 式底部工具栏：全部直接可点，不再藏二级面板
            HStack(spacing: 2) {
                PlayerToolButton(icon: "speedometer", title: "\(formatSpeed(model.speed))x") {
                    showSpeedMenu = true
                }
                PlayerToolButton(icon: "list.bullet", title: "选集") {
                    showEpisodes = true
                }
                PlayerToolButton(icon: currentFill.icon, title: currentFill.shortTitle) {
                    cycleFillMode()
                }
                PlayerToolButton(
                    icon: isLandscape ? "rectangle.portrait.rotate" : "rectangle.landscape.rotate",
                    title: isLandscape ? "竖屏" : "横屏"
                ) {
                    toggleOrientation()
                }
                PlayerToolButton(icon: "pip.enter", title: pip.isActive ? "画中画中" : "画中画", highlighted: pip.isActive) {
                    enterPiPManually()
                }
                PlayerToolButton(icon: "arrow.counterclockwise", title: "复位") {
                    resetTransform()
                }
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(Color.black.opacity(0.38))
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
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
        withAnimation(.easeInOut(duration: 0.18)) {
            model.isLocked = true
            model.showControls = false
        }
    }

    private func cycleFillMode() {
        let next = currentFill.next
        transformState.fill = next
        surface.view?.apply(transformState)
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
        flashHUD("正在进入画中画…", icon: "pip.enter")
        scheduleHideControls()
    }

    // MARK: - 播放进度

    private func handleTick(_ time: Double) {
        guard settings.rememberProgress, model.duration > 1, time >= 1 else { return }
        guard abs(time - lastSavedTime) >= 1.5 else { return }
        guard time < model.duration - 2.0 else { return }
        lastSavedTime = time
        progress.update(id: currentItem.id, time: time, duration: model.duration)
    }

    private func saveProgressNow() {
        let t = model.currentTime
        let d = model.duration
        guard d > 1, t.isFinite, d.isFinite else { return }
        if settings.rememberProgress, t >= 1, t < d - 2.0 {
            progress.update(id: currentItem.id, time: t, duration: d)
            lastSavedTime = t
        }
    }

    private func saveTransform() {
        PlayerTransform.save(transformState, for: currentItem.id)
    }

    // MARK: - HUD / 控制层自动隐藏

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
        PiPManager.prepareAudioSession()
        IdleTimer.setEnabled(true)   // 播放页保持屏幕常亮
        let landscape = OrientationControl.isLandscape()
        isLandscape = landscape
        OrientationControl.lock(landscape ? .landscapeRight : .portrait)
        // 宽高比自动识别：允许覆盖初始方向；手动切换只在当前视频内生效
        didManualOrientation = false
        didAutoOrient = false
        pip.allowsAutoStartInBackground = settings.autoPiPInBackground

        model.progressKey = currentItem.id
        model.loopEnabled = settings.loopPlayback
        model.onReachedEnd = { [weak modelRef = model] in
            guard let modelRef else { return }
            PlaybackProgressStore.shared.remove(id: modelRef.progressKey)
        }
        loadPlayback(for: currentItem, resumeFromSaved: true, autoPlay: true)
        startPiPAttachPolling(attempts: 30)
        scheduleHideControls()
    }

    private func loadPlayback(for item: VideoItem, resumeFromSaved: Bool, autoPlay: Bool, hudMessage: String? = nil) {
        do {
            let url = try library.temporaryPlaybackURL(for: item)
            let old = tempURL
            tempURL = url
            if let old, old != url { library.removeTemporaryFile(old) }
            model.load(url: url)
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

private struct PlayerToolButton: View {
    let icon: String
    let title: String
    let highlighted: Bool
    let action: () -> Void

    init(icon: String, title: String, highlighted: Bool = false, action: @escaping () -> Void) {
        self.icon = icon
        self.title = title
        self.highlighted = highlighted
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .semibold))
                    .frame(height: 20)
                Text(title)
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .foregroundStyle(highlighted ? DS.accent : Color.white)
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(highlighted ? Color.white.opacity(0.18) : Color.clear)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
