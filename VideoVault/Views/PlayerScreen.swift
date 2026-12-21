import SwiftUI
import AVFoundation

/// 全屏播放器页面：统一手势 + 画面变换 + 画中画 + 选集 + 玻璃控制层。
struct PlayerScreen: View {
    let item: VideoItem
    let onExit: () -> Void

    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var library: VideoLibrary
    @StateObject private var model = PlayerViewModel()
    @ObservedObject private var pip = PiPManager.shared

    @State private var transformState: PlayerTransform.State
    @State private var moveStart: PlayerTransform.State = PlayerTransform.State()
    @State private var playerLayer: AVPlayerLayer?
    @State private var hudText: String?
    @State private var hudProgress: CGFloat?
    @State private var hideWork: DispatchWorkItem?
    @State private var showSpeedMenu = false
    @State private var showEpisodes = false
    @State private var showTools = false
    @Environment(\.dismiss) private var dismiss

    init(item: VideoItem, onExit: @escaping () -> Void) {
        self.item = item
        self.onExit = onExit
        _transformState = State(initialValue: PlayerTransform.load(for: item.id))
    }

    private var episodes: [VideoItem] { library.episodes(for: item) }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            PlayerView(
                player: model.player,
                onTap: { toggleControls() },
                onDoubleTap: { model.togglePlay() },
                onPanBegan: { axis in
                    if axis == .seek {
                        hudText = "\(formatTime(model.currentTime)) / \(formatTime(model.duration))"
                        hudProgress = model.duration > 0 ? CGFloat(model.currentTime / model.duration) : 0
                    }
                },
                onPanProgress: { axis, value in handlePan(axis: axis, value: value) },
                onPanEnded: { hudText = nil; hudProgress = nil },
                onPinch: { velocity in
                    let factor = velocity > 0 ? 0.25 : -0.25
                    let newSpeed = min(3.0, max(0.5, model.speed + factor))
                    model.setSpeed(newSpeed)
                    flashHUD("倍速 \(formatSpeed(newSpeed))x")
                },
                onMoveBegan: { moveStart = transformState },
                onMoveChanged: { delta in
                    transformState.offsetX = moveStart.offsetX + delta.x
                    transformState.offsetY = moveStart.offsetY + delta.y
                    applyTransform()
                },
                onMoveEnded: { PlayerTransform.save(transformState, for: item.id) },
                baselineProvider: { axis in baseline(for: axis) },
                onLayerReady: { layer in
                    playerLayer = layer
                    PlayerTransform.apply(transformState, to: layer)
                }
            )
            .ignoresSafeArea()

            if let text = hudText {
                HUDView(text: text, progress: hudProgress).transition(.opacity)
            }

            if model.showControls {
                controlsOverlay.transition(.opacity)
            }

            if model.isLocked {
                VStack {
                    Spacer()
                    Button {
                        withAnimation { model.isLocked = false }
                    } label: {
                        Image(systemName: "lock.fill")
                            .font(.title2).foregroundStyle(.white)
                            .padding(14).background(.black.opacity(0.45), in: Circle())
                    }
                    .padding(.bottom, 40)
                }
            }
        }
        .statusBar(hidden: true)
        .onAppear(perform: setup)
        .onDisappear(perform: cleanup)
        .sheet(isPresented: $showSpeedMenu) { speedSheet }
        .sheet(isPresented: $showEpisodes) {
            EpisodeSheet(current: item, episodes: episodes) { newItem in
                switchEpisode(to: newItem)
            }
        }
        .sheet(isPresented: $showTools) { toolsSheet }
    }

    // MARK: - 手势

    private func baseline(for axis: PanAxis) -> CGFloat {
        switch axis {
        case .brightness: return SystemBrightness.current
        case .volume: return CGFloat(SystemVolume.shared.current)
        case .seek: return model.currentTime
        }
    }

    private func handlePan(axis: PanAxis, value: CGFloat) {
        switch axis {
        case .brightness:
            let v = min(1, max(0.05, value))
            SystemBrightness.set(v)
            hudText = "亮度"; hudProgress = v
        case .volume:
            let v = min(1, max(0, value))
            SystemVolume.shared.set(Float(v))
            hudText = "音量"; hudProgress = v
        case .seek:
            guard model.duration > 0 else { return }
            let t = min(model.duration, max(0, value))
            model.seek(to: t)
            hudText = "\(formatTime(t)) / \(formatTime(model.duration))"
            hudProgress = CGFloat(t / model.duration)
        }
    }

    private func applyTransform() {
        guard let layer = playerLayer else { return }
        PlayerTransform.apply(transformState, to: layer)
    }

    // MARK: - 控制层

    private var controlsOverlay: some View {
        VStack {
            HStack(spacing: 16) {
                Button { exitPlayer() } label: {
                    Image(systemName: "chevron.left").font(.title2.weight(.semibold))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.displayName).font(.headline).lineLimit(1)
                    if model.duration > 0 {
                        Text("总时长 \(formatTime(model.duration))").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button { withAnimation { model.isLocked = true } } label: {
                    Image(systemName: "lock.open")
                }
                Button { showTools = true } label: {
                    Image(systemName: "slider.horizontal.3")
                }
            }
            .foregroundStyle(.white)
            .padding()
            .background(LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .top, endPoint: .bottom))

            Spacer()

            HStack(spacing: 54) {
                Button { model.skip(-10) } label: { Image(systemName: "gobackward.10").font(.title) }
                Button { model.togglePlay() } label: {
                    Image(systemName: model.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 56))
                }
                Button { model.skip(10) } label: { Image(systemName: "goforward.10").font(.title) }
            }
            .foregroundStyle(.white)
            .padding(.bottom, 16)

            HStack(spacing: 20) {
                Button { showSpeedMenu = true } label: { Text(formatSpeed(model.speed) + "x") }
                Button { showEpisodes = true } label: {
                    Label("选集 \(episodes.count)", systemImage: "list.bullet")
                }
                Spacer()
                Button { pip.start() } label: {
                    Image(systemName: "pip.enter")
                        .foregroundStyle(pip.isPossible ? .white : .white.opacity(0.45))
                }
                Button { exitPlayer() } label: {
                    Image(systemName: "rectangle.fill.on.rectangle.fill")
                }
            }
            .foregroundStyle(.white)
            .font(.subheadline)
            .padding(.horizontal, 8)

            VStack(spacing: 8) {
                HStack(spacing: 12) {
                    Text(formatTime(model.currentTime)).monospacedDigit()
                    Slider(
                        value: Binding(get: { model.currentTime }, set: { model.seek(to: $0) }),
                        in: 0...max(model.duration, 0.1)
                    )
                    .tint(.red)
                    Text(formatTime(model.duration)).monospacedDigit()
                }
                .font(.caption).foregroundStyle(.white)
            }
            .padding()
            .background(LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .top, endPoint: .bottom))
        }
    }

    // MARK: - 工具面板（旋转 / 横竖屏 / 画面 / 复位）

    private var toolsSheet: some View {
        NavigationStack {
            List {
                Section("画面旋转") {
                    HStack(spacing: 14) {
                        ForEach([0, 90, 180, 270], id: \.self) { angle in
                            Button {
                                transformState.rotation = angle
                                applyTransform()
                                PlayerTransform.save(transformState, for: item.id)
                            } label: {
                                VStack(spacing: 6) {
                                    Image(systemName: "rotate.right")
                                        .rotationEffect(.degrees(Double(angle)))
                                    Text("\(angle)°").font(.caption)
                                }
                                .frame(maxWidth: .infinity).padding(.vertical, 10)
                                .foregroundStyle(transformState.rotation == angle ? DS.accent : .primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Section("屏幕方向") {
                    HStack(spacing: 12) {
                        Button("竖屏") { OrientationControl.lock(.portrait) }
                        Button("横屏") { OrientationControl.lock(.landscapeRight) }
                        Button("自动") { OrientationControl.unlockAll() }
                    }
                    .buttonStyle(.borderedProminent).tint(DS.accent)
                }
                Section("画面填充") {
                    Picker("模式", selection: Binding(
                        get: { PlayerTransform.FillMode(rawValue: transformState.fillMode) ?? .aspect },
                        set: { newMode in
                            transformState.fillMode = newMode.rawValue
                            applyTransform()
                            PlayerTransform.save(transformState, for: item.id)
                        }
                    )) {
                        ForEach(PlayerTransform.FillMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                Section {
                    Button("复位画面（旋转/填充/位置）") {
                        transformState = PlayerTransform.State()
                        applyTransform()
                        PlayerTransform.save(transformState, for: item.id)
                    }
                    Toggle("返回时开启画中画", isOn: $settings.pipOnExit)
                }
            }
            .navigationTitle("画面工具")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { showTools = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var speedSheet: some View {
        VStack(spacing: 12) {
            Text("播放倍速").font(.headline).padding(.top)
            ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0], id: \.self) { s in
                Button {
                    model.setSpeed(s); showSpeedMenu = false
                } label: {
                    HStack {
                        Text(formatSpeed(s) + "x")
                        Spacer()
                        if abs(model.speed - s) < 0.01 { Image(systemName: "checkmark") }
                    }
                    .padding(.vertical, 6)
                }
            }
            Spacer()
        }
        .padding()
        .presentationDetents([.medium])
    }

    private func flashHUD(_ text: String) {
        hudText = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [self] in
            if hudText == text { hudText = nil }
        }
    }

    private func toggleControls() {
        guard !model.isLocked else { return }
        withAnimation { model.showControls.toggle() }
        if model.showControls { scheduleHideControls() }
    }

    private func scheduleHideControls() {
        hideWork?.cancel()
        guard settings.autoHideControls else { return }
        let work = DispatchWorkItem { withAnimation { model.showControls = false } }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
    }

    // MARK: - 生命周期

    private func setup() {
        PiPManager.prepareAudioSession()
        IdleTimer.setEnabled(true)   // 播放页保持屏幕常亮
        do {
            let url = try library.temporaryPlaybackURL(for: item)
            model.load(url: url)
            model.loopEnabled = settings.loopPlayback
            schedulePiPSetup(attempts: 20)
            model.setSpeed(settings.defaultSpeed)
            if settings.rememberProgress {
                let saved = UserDefaults.standard.double(forKey: "vv.progress.\(item.id.uuidString)")
                if saved > 0 { model.seek(to: saved) }
            }
            model.play()
            scheduleHideControls()
        } catch {
            flashHUD("打开失败：\(error.localizedDescription)")
        }
    }

    private func schedulePiPSetup(attempts: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak model] in
            guard let model, let layer = self.playerLayer, model.player.currentItem != nil else { return }
            self.pip.attach(playerLayer: layer)
        }
    }

    private func cleanup() {
        hideWork?.cancel()
        UserDefaults.standard.set(model.currentTime, forKey: "vv.progress.\(item.id.uuidString)")
        if !pip.isActive { model.stop() }
        IdleTimer.setEnabled(false)   // 恢复自动锁屏
    }

    private func exitPlayer() {
        if settings.pipOnExit && pip.isSupported {
            pip.start()   // 单例持有播放器，dismiss 后画中画继续
        }
        onExit()
        dismiss()
    }

    private func switchEpisode(to newItem: VideoItem) {
        UserDefaults.standard.set(model.currentTime, forKey: "vv.progress.\(item.id.uuidString)")
        let saved = UserDefaults.standard.double(forKey: "vv.progress.\(newItem.id.uuidString)")
        transformState = PlayerTransform.load(for: newItem.id)
        do {
            let url = try library.temporaryPlaybackURL(for: newItem)
            model.load(url: url)
            if saved > 0 { model.seek(to: saved) }
            model.play()
            applyTransform()
        } catch {
            flashHUD("切换失败：\(error.localizedDescription)")
        }
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "00:00" }
        let total = Int(seconds)
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    private func formatSpeed(_ value: Double) -> String {
        if value == value.rounded() { return "\(Int(value))" }
        return String(format: "%.2f", value).replacingOccurrences(of: "0$", with: "", options: .regularExpression)
    }
}

/// 居中 HUD
private struct HUDView: View {
    let text: String
    let progress: CGFloat?

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 34))
            Text(text).font(.headline).monospacedDigit()
            if let progress {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.25))
                        Capsule().fill(.white).frame(width: geo.size.width * min(1, max(0, progress)))
                    }
                }
                .frame(width: 180, height: 5)
            }
        }
        .padding(24)
        .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 18))
        .foregroundStyle(.white)
    }

    private var icon: String {
        if text == "亮度" { return "sun.max.fill" }
        if text == "音量" { return "speaker.wave.3.fill" }
        return "arrow.left.and.right"
    }
}
