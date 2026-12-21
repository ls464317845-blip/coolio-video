import SwiftUI
import AVFoundation

/// 全屏播放器页面：统一手势 + 玻璃控制层 + HUD + 画中画。
struct PlayerScreen: View {
    let item: VideoItem
    let onExit: () -> Void

    @EnvironmentObject private var settings: AppSettings
    @StateObject private var model = PlayerViewModel()
    @StateObject private var pip = PictureInPictureController()
    @State private var playerLayer: AVPlayerLayer?
    @State private var hudText: String?
    @State private var hudProgress: CGFloat?
    @State private var hideWork: DispatchWorkItem?
    @State private var showSpeedMenu = false
    @Environment(\.dismiss) private var dismiss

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
                baselineProvider: { axis in baseline(for: axis) },
                onLayerReady: { layer in playerLayer = layer }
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
    }

    // MARK: - 手势基线（绝对调节，三轴手感一致）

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
            hudText = "亮度"
            hudProgress = v

        case .volume:
            let v = min(1, max(0, value))
            SystemVolume.shared.set(Float(v))
            hudText = "音量"
            hudProgress = v

        case .seek:
            guard model.duration > 0 else { return }
            let t = min(model.duration, max(0, value))
            model.seek(to: t)
            hudText = "\(formatTime(t)) / \(formatTime(model.duration))"
            hudProgress = CGFloat(t / model.duration)
        }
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
                Menu {
                    Button("循环播放") { settings.loopPlayback.toggle() }
                    Button("记住播放进度") { settings.rememberProgress.toggle() }
                    Button("返回时画中画") { settings.pipOnExit.toggle() }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
            .foregroundStyle(.white)
            .padding()
            .background(LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .top, endPoint: .bottom))

            Spacer()

            HStack(spacing: 60) {
                Button { model.skip(-10) } label: { Image(systemName: "gobackward.10").font(.title) }
                Button { model.togglePlay() } label: {
                    Image(systemName: model.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 56))
                }
                Button { model.skip(10) } label: { Image(systemName: "goforward.10").font(.title) }
            }
            .foregroundStyle(.white)
            .padding(.bottom, 24)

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

                HStack(spacing: 24) {
                    Button { showSpeedMenu = true } label: { Text(formatSpeed(model.speed) + "x") }
                    Spacer()
                    Button { pip.start() } label: {
                        Image(systemName: "pip.enter")
                            .foregroundStyle(pip.isPossible ? .white : .white.opacity(0.4))
                    }
                    .disabled(!pip.isSupported)
                    Button { exitPlayer() } label: {
                        Image(systemName: "rectangle.fill.on.rectangle.fill")
                    }
                }
                .foregroundStyle(.white)
                .font(.subheadline)
            }
            .padding()
            .background(LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .top, endPoint: .bottom))
        }
        .sheet(isPresented: $showSpeedMenu) { speedSheet }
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
        do {
            let url = try VideoLibrary.shared.temporaryPlaybackURL(for: item)
            model.load(url: url)
            model.loopEnabled = settings.loopPlayback

            // PiP：等待 layer 进入窗口层级且视频 ready 后再初始化，多次尝试直到成功
            schedulePiPSetup(attempts: 20)

            model.setSpeed(settings.defaultSpeed)
            if settings.rememberProgress {
                let key = "vv.progress.\(item.id.uuidString)"
                let saved = UserDefaults.standard.double(forKey: key)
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
            self.pip.setup(with: layer)
            if !self.pip.isPossible && attempts > 0 {
                self.schedulePiPSetup(attempts: attempts - 1)
            }
        }
    }

    private func cleanup() {
        hideWork?.cancel()
        let key = "vv.progress.\(item.id.uuidString)"
        if settings.rememberProgress {
            UserDefaults.standard.set(model.currentTime, forKey: key)
        }
        // 若已进入画中画，不打断；否则停止播放
        if !pip.isActive { model.stop() }
    }

    private func exitPlayer() {
        if settings.pipOnExit && pip.isSupported {
            pip.start()
        }
        onExit()
        dismiss()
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
