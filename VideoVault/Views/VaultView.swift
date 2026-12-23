import SwiftUI
import UniformTypeIdentifiers
import LocalAuthentication

/// 私密（加密）文件夹：未配置 -> 设置密码；已锁定 -> 人脸/密码解锁；已解锁 -> 视频列表。
/// 不再是 Tab，改为从「设置」和「我的视频」入口进入。
struct VaultView: View {
    @EnvironmentObject private var crypto: CryptoManager
    @EnvironmentObject private var library: VideoLibrary
    @EnvironmentObject private var settings: AppSettings

    @State private var password = ""
    @State private var confirmPassword = ""
    @State private var setupError: String?
    @State private var unlockError: String?
    @State private var showImporter = false
    @State private var playing: VideoItem?

    private func play(_ item: VideoItem) {
        OrientationControl.prepareForPlayback(landscape: library.isLandscapeVideo(item))
        playing = item
    }

    var body: some View {
        Group {
            if !crypto.isConfigured {
                setupView
            } else if !crypto.isUnlocked {
                unlockView
            } else {
                unlockedView
            }
        }
        .navigationTitle("私密文件夹")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { crypto.refresh() }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.movie, .video],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls): Task { await library.importVideos(from: urls, toVault: true) }
            case .failure(let error): library.errorMessage = error.localizedDescription
            }
        }
        .alert("提示", isPresented: Binding(
            get: { library.errorMessage != nil },
            set: { if !$0 { library.errorMessage = nil } }
        )) { Button("好", role: .cancel) {} } message: { Text(library.errorMessage ?? "") }
        .fullScreenCover(item: $playing) { item in
            PlayerScreen(item: item) { playing = nil }
        }
        // 画中画点「还原」：播放页此前已退出，这里重新打开该私密视频的播放页
        .onReceive(NotificationCenter.default.publisher(for: .pipRestoreRequested)) { note in
            guard let item = note.object as? VideoItem, item.isEncrypted, playing == nil else { return }
            guard crypto.isUnlocked else { return }
            play(item)
        }
    }

    // MARK: - 首次设置

    private var setupView: some View {
        ScrollView {
            VStack(spacing: 20) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 60))
                    .foregroundStyle(.orange)
                    .padding(.top, 30)
                Text("创建私密文件夹").font(.title2.bold())
                Text("视频将以 AES-256 加密保存。默认可用面容 ID 解锁，也可使用密码。")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).padding(.horizontal)

                GlassCard {
                    VStack(spacing: 14) {
                        SecureField("设置密码（至少 4 位）", text: $password)
                            .textFieldStyle(.roundedBorder)
                        SecureField("再次输入密码", text: $confirmPassword)
                            .textFieldStyle(.roundedBorder)
                        if let setupError {
                            Text(setupError).font(.caption).foregroundStyle(.red)
                        }
                        Button { createVault() } label: {
                            Text("创建并启用").font(.headline).frame(maxWidth: .infinity).padding(12)
                        }
                        .buttonStyle(.borderedProminent).tint(.orange)
                        .disabled(password.count < 4)
                    }
                }
            }
        }
    }

    // MARK: - 解锁

    private var unlockView: some View {
        VStack(spacing: 24) {
            Spacer()
            Image(systemName: "lock.fill").font(.system(size: 58)).foregroundStyle(.orange)
            Text("私密文件夹已锁定").font(.headline)

            if settings.unlockMethod == .faceID {
                Button { Task { await faceUnlock() } } label: {
                    Label("使用\(BiometricAuth.biometricName)解锁", systemImage: "faceid")
                        .font(.headline).frame(maxWidth: .infinity).padding(14)
                }
                .buttonStyle(.borderedProminent).tint(.orange).padding(.horizontal)
                Button("改用密码") { settings.unlockMethod = .password }.font(.subheadline)
            } else {
                SecureField("输入密码", text: $password)
                    .textFieldStyle(.roundedBorder).padding(.horizontal)
                Button { passwordUnlock() } label: {
                    Text("解锁").font(.headline).frame(maxWidth: .infinity).padding(14)
                }
                .buttonStyle(.borderedProminent).tint(.orange).padding(.horizontal)
                Button("改用\(BiometricAuth.biometricName)") { settings.unlockMethod = .faceID }.font(.subheadline)
            }

            if let unlockError { Text(unlockError).font(.caption).foregroundStyle(.red) }
            Spacer()
        }
    }

    // MARK: - 已解锁

    private var unlockedView: some View {
        ScrollView {
            VStack(spacing: 16) {
                Button { showImporter = true } label: {
                    HStack {
                        Image(systemName: "square.and.arrow.down.fill")
                        Text("导入视频到私密文件夹")
                        Spacer()
                        Image(systemName: "chevron.right")
                    }
                    .padding(14)
                    .background {
                        RoundedRectangle(cornerRadius: DS.corner, style: .continuous).fill(.ultraThinMaterial)
                    }
                }
                .buttonStyle(.plain)

                if library.vaultVideos.isEmpty {
                    GlassCard {
                        VStack(spacing: 12) {
                            Image(systemName: "lock.open").font(.system(size: 40)).foregroundStyle(.secondary)
                            Text("文件夹为空").font(.headline)
                            Text("在「我的视频」中长按视频可移入，或直接导入。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 20)
                    }
                } else {
                    GlassCard(padding: 10) {
                        VStack(spacing: 0) {
                            ForEach(library.vaultVideos) { item in
                                VideoRow(item: item) { play(item) }
                                    .contextMenu {
                                        Button { do { try library.moveToPlain(item) } catch { library.errorMessage = error.localizedDescription } } label: {
                                            Label("移出私密文件夹", systemImage: "lock.open")
                                        }
                                        Button(role: .destructive) { library.delete(item) } label: {
                                            Label("删除", systemImage: "trash")
                                        }
                                    }
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("锁定") { crypto.lock() }
            }
        }
    }

    // MARK: - 动作

    private func createVault() {
        guard password == confirmPassword else { setupError = "两次密码不一致"; return }
        guard password.count >= 4 else { setupError = "密码至少 4 位"; return }
        do {
            try crypto.configure(password: password)
            password = ""; confirmPassword = ""; setupError = nil
            settings.unlockMethod = .faceID
        } catch { setupError = error.localizedDescription }
    }

    private func passwordUnlock() {
        do { try crypto.unlock(password: password); password = ""; unlockError = nil }
        catch { unlockError = error.localizedDescription }
    }

    private func faceUnlock() async {
        do {
            let context = try await BiometricAuth.evaluate(reason: "解锁私密视频文件夹")
            try crypto.unlockWithBiometry(context: context)
            await MainActor.run { unlockError = nil }
        } catch {
            await MainActor.run { unlockError = error.localizedDescription }
        }
    }
}

/// 移入私密文件夹时若已锁定，先解锁再移动（支持单个视频、文件夹全部视频、多选批量）。
struct MoveToPrivateSheet: View {
    let items: [VideoItem]
    /// 顶部说明文字，例如视频名 / 「文件夹「download」」
    let subtitle: String
    let completion: (_ moved: Int, _ failed: Int, _ firstError: String?) -> Void

    @EnvironmentObject private var crypto: CryptoManager
    @EnvironmentObject private var library: VideoLibrary
    @EnvironmentObject private var settings: AppSettings
    @State private var password = ""
    @State private var moveError: String?

    /// 单个视频（保持原有调用方式）
    init(item: VideoItem, completion: @escaping (Bool) -> Void) {
        self.items = [item]
        self.subtitle = item.name
        self.completion = { moved, _, _ in completion(moved > 0) }
    }

    /// 批量：文件夹下全部视频 / 多选视频
    init(batch items: [VideoItem], subtitle: String,
         completion: @escaping (_ moved: Int, _ failed: Int, _ firstError: String?) -> Void) {
        self.items = items
        self.subtitle = subtitle
        self.completion = completion
    }

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.fill").font(.system(size: 44)).foregroundStyle(.orange)
            Text("移入私密文件夹").font(.headline)
            Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            if items.count > 1 {
                Text("共 \(items.count) 个视频")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
            }

            if settings.unlockMethod == .faceID {
                Button { Task { await faceAndMove() } } label: {
                    Label("使用\(BiometricAuth.biometricName)解锁并移入", systemImage: "faceid")
                        .frame(maxWidth: .infinity).padding(12)
                }
                .buttonStyle(.borderedProminent).tint(.orange)
                Button("改用密码") { settings.unlockMethod = .password }.font(.caption)
            } else {
                SecureField("密码", text: $password).textFieldStyle(.roundedBorder)
                Button { passwordAndMove() } label: {
                    Text("解锁并移入").frame(maxWidth: .infinity).padding(12)
                }
                .buttonStyle(.borderedProminent).tint(.orange)
            }
            if let moveError { Text(moveError).font(.caption).foregroundStyle(.red) }
        }
        .padding(20)
    }

    private func doMove() {
        let result = library.moveToVaultBatch(items)
        if result.moved > 0 {
            completion(result.moved, result.failed, result.firstError)
        } else {
            moveError = result.firstError ?? "移入失败"
        }
    }

    private func passwordAndMove() {
        do { try crypto.unlock(password: password); doMove() }
        catch { self.moveError = error.localizedDescription }
    }

    private func faceAndMove() async {
        do {
            let context = try await BiometricAuth.evaluate(reason: "解锁并移入私密文件夹")
            try crypto.unlockWithBiometry(context: context)
            await MainActor.run { doMove() }
        } catch {
            await MainActor.run { self.moveError = error.localizedDescription }
        }
    }
}
