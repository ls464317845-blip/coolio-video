import SwiftUI
import AVFoundation
import Combine
import UIKit

/// 全屏播放器页面。
/// 布局参考 VLC / Infuse / nPlayer：顶部返回+标题+锁定；中间跳过/播放；底部玻璃面板直接放置
/// 进度条、倍速、选集、画面填充、旋转、横竖屏切换、画中画、复位画面，以及手势提示。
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
            }
        }
        .statusBar(hidden: true)
        .persistentSystemOverlays(.hidden)
        .onAppear(perform: setup)
        .onDisappear(perform: cleanup)
        .onChange(of: scenePhase) { _, phase in
            if phase == .background || phase == .inactive {
                saveProgressNow()
            }
        }
        .onReceive(model.$currentTime) { time in
            handleTick(time)
        }
        .sheet(isPresented: $showSpeedMenu) { speedSheet }
        .sheet(isPresented: $showEpisodes) {
            EpisodeSheet(current: currentItem, episodes: episodes) { newItem in
                switchEpisode(to: newItem)
            }
        }
    }

    // MARK: - 手势处理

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
        PlayerTransform.save(transformState, for: currentItem.id)
        flashHUD("缩放 \(formatZoom(transformState.zoom))x", icon: "arrow.up.left.and.arrow.down.right", progress: nil, autoHide: 1.0)
        scheduleHideControls()
    }

    private func handleDoubleTap() {
        guard !model.isLocked else { return }
        model.togglePlay()
        flashHUD(model.isPlaying ? "播放" : "暂停", icon: model.isPlaying ? "play.fill" : "pause.fill", autoHide: 0.8)
    }

    // MARK: - 控制层（直接可操作）

    private var controlsOverlay: some View {
        VStack(spacing: 0) {
            topBar
            Spacer(minLength: 0)
            centerControls
            Spacer(minLength: 0)
            bottomPanel
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Button { exitPlayer() } label: {
                Image(systemName: "chevron.left")
                    .font(.title3.weight(.semibold))
                    .frame(width: 40, height: 40)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(currentItem.displayName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text("\(formatTime(model.currentTime)) / \(formatTime(model.duration))")
                    .font(.caption2)
                    .monospacedDigit()
                    .opacity(0.8)
            }
            Spacer(minLength: 8)
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    model.isLocked = true
                    model.showControls = false
                }
            } label: {
                Image(systemName: "lock.open")
                    .font(.body.weight(.semibold))
                    .frame(width: 40, height: 40)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 28)
        .background {
            LinearGradient(
                colors: [Color.black.opacity(0.72), Color.black.opacity(0.0)],
                startPoint: .top, endPoint: .bottom
            )
        }
    }

    private var centerControls: some View {
        HStack(spacing: 46) {
            Button {
                model.skip(-10)
                flashHUD("快退 10 秒", icon: "gobackward.10")
                scheduleHideControls()
            } label: {
                Image(systemName: "gobackward.10").font(.system(size: 30, weight: .semibold))
            }
            Button {
                model.togglePlay()
                scheduleHideControls()
            } label: {
                Image(systemName: model.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 68))
            }
            Button {
                model.skip(10)
                flashHUD("快进 10 秒", icon: "goforward.10")
                scheduleHideControls()
            } label: {
                Image(systemName: "goforward.10").font(.system(size: 30, weight: .semibold))
            }
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.5), radius: 8, y: 2)
    }

    private var bottomPanel: some View {
        VStack(spacing: 10) {
            // 进度条
            HStack(spacing: 8) {
                Text(formatTime(model.currentTime))
                    .font(.caption2).monospacedDigit()
                    .frame(width: 42, alignment: .leading)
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
                    .frame(width: 42, alignment: .trailing)
            }

            // 播放页直接操作的功能按钮
            HStack(spacing: 4) {
                PlayerToolButton(icon: "speedometer", title: "\(formatSpeed(model.speed))x") {
                    showSpeedMenu = true
                }
                PlayerToolButton(icon: "list.bullet", title: "选集") {
                    showEpisodes = true
                }
                PlayerToolButton(icon: currentFill.icon, title: "画面·\(currentFill.shortTitle)") {
                    cycleFillMode()
                }
                PlayerToolButton(icon: "rotate.right", title: "旋转") {
                    rotateClockwise()
                }
                PlayerToolButton(icon: isLandscape ? "rectangle.portrait.rotate" : "rectangle.landscape.rotate",
                                 title: isLandscape ? "竖屏" : "横屏") {
                    toggleOrientation()
                }
                PlayerToolButton(icon: "pip.enter", title: "画中画", highlighted: pip.isActive) {
                    startPiP()
                }
            }

            HStack(spacing: 14) {
                Button {
                    resetTransform()
                } label: {
                    Label("复位画面", systemImage: "arrow.counterclockwise")
                }
                Spacer(minLength: 4)
                Text("双指缩放/移动 · 左右滑进度 · 左亮度 · 右音量")
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .font(.caption2)
            .foregroundStyle(.white.opacity(0.78))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .padding(.bottom, 10)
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
                    .background(Color.black.opacity(0.5), in: Circle())
                    .overlay {
                        Circle().strokeBorder(Color.white.opacity(0.2), lineWidth: 0.5)
                    }
            }
            .padding(.bottom, 44)
        }
    }

    // MARK: - 播放页按钮动作

    private func cycleFillMode() {
        let next = currentFill.next
        transformState.fill = next
        PlayerTransform.save(transformState, for: currentItem.id)
        flashHUD("画面：\(next.title)", icon: next.icon)
        scheduleHideControls()
    }

    private func rotateClockwise() {
        let next = (transformState.rotation + 90) % 360
        transformState.rotation = next
        // 旋转后复位平移，避免画面移出屏幕
        transformState.offsetX = 0
        transformState.offsetY = 0
        PlayerTransform.save(transformState, for: currentItem.id)
        flashHUD("旋转 \(next)°", icon: "rotate.right")
        scheduleHideControls()
    }

    private func toggleOrientation() {
        transformState.offsetX = 0
        transformState.offsetY = 0
        if isLandscape {
            OrientationControl.lock(.portrait)
            isLandscape = false
            flashHUD("竖屏", icon: "rectangle.portrait.rotate")
        } else {
            OrientationControl.lock(.landscapeRight)
            isLandscape = true
            flashHUD("横屏", icon: "rectangle.landscape.rotate")
        }
        scheduleHideControls()
    }

    private func resetTransform() {
        transformState = PlayerTransform.State()
        PlayerTransform.save(transformState, for: currentItem.id)
        flashHUD("画面已复位", icon: "arrow.counterclockwise")
        scheduleHideControls()
    }

    private func startPiP() {
        guard pip.isSupported else {
            flashHUD("此设备不支持画中画", icon: "pip.exit")
            return
        }
        if pip.isActive {
            flashHUD("画中画已开启", icon: "pip.enter")
            return
        }
        pip.start()
        flashHUD("正在开启画中画…", icon: "pip.enter")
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

    // MARK: - 生命周期

    private func setup() {
        PiPManager.prepareAudioSession()
        IdleTimer.setEnabled(true)   // 播放页保持屏幕常亮
        isLandscape = OrientationControl.isLandscape()
        model.progressKey = currentItem.id
        model.loopEnabled = settings.loopPlayback
        model.onReachedEnd = { [weak modelRef = model] in
            guard let modelRef else { return }
            PlaybackProgressStore.shared.remove(id: modelRef.progressKey)
        }
        do {
            let url = try library.temporaryPlaybackURL(for: currentItem)
            model.load(url: url)
            model.setSpeed(settings.defaultSpeed)
            if settings.rememberProgress {
                let saved = progress.time(for: currentItem.id)
                if saved > 1 { model.seek(to: saved) }
            }
            model.play()
            lastSavedTime = -100
        } catch {
            flashHUD("打开失败：\(error.localizedDescription)", icon: "exclamationmark.triangle.fill", autoHide: 3.0)
        }
        startPiPAttachPolling(attempts: 30)
        scheduleHideControls()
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

    private func cleanup() {
        pipToken += 1
        hideToken += 1
        hudToken += 1
        saveProgressNow()
        if !pip.isActiveOrPending {
            model.stop()
        }
        IdleTimer.setEnabled(false)   // 离开播放页恢复自动锁屏
    }

    private func exitPlayer() {
        saveProgressNow()
        if settings.pipOnExit && pip.isSupported {
            if let view = surface.view,
               view.window != nil,
               view.bounds.width > 1,
               let player = view.playerLayer.player,
               player.currentItem != nil {
                pip.attach(playerLayer: view.playerLayer)
            }
            pip.start(restoreItem: currentItem)
        } else {
            model.stop()
        }
        onExit()
        dismiss()
    }

    private func switchEpisode(to newItem: VideoItem) {
        saveProgressNow()
        currentItem = newItem
        transformState = PlayerTransform.load(for: newItem.id)
        interactionStart = transformState
        model.progressKey = newItem.id
        lastSavedTime = -100
        do {
            let url = try library.temporaryPlaybackURL(for: newItem)
            model.load(url: url)
            model.setSpeed(settings.defaultSpeed)
            if settings.rememberProgress {
                let saved = progress.time(for: newItem.id)
                if saved > 1 { model.seek(to: saved) }
            }
            model.play()
            flashHUD("正在播放：\(newItem.displayName)", icon: "play.fill", autoHide: 1.5)
        } catch {
            flashHUD("切换失败：\(error.localizedDescription)", icon: "exclamationmark.triangle.fill", autoHide: 2.5)
        }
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
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let total = Int(seconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%02d:%02d", m, s)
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
                    .minimumScaleFactor(0.65)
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
