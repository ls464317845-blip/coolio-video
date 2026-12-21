import SwiftUI
import UniformTypeIdentifiers
import LocalAuthentication

/// 加密文件夹：未配置 -> 设置密码；已锁定 -> 人脸/密码解锁；已解锁 -> 视频列表。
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
        .navigationTitle("加密文件夹")
        .onAppear { crypto.refresh() }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.movie, .video],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                Task { await library.importVideos(from: urls, toVault: true) }
            case .failure(let error):
                library.errorMessage = error.localizedDescription
            }
        }
        .alert("提示", isPresented: Binding(
            get: { library.errorMessage != nil },
            set: { if !$0 { library.errorMessage = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(library.errorMessage ?? "")
        }
    }

    // MARK: - 首次设置

    private var setupView: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 64))
                .foregroundStyle(.orange)
            Text("创建加密文件夹")
                .font(.title2.bold())
            Text("设置密码后，视频将以 AES-256 加密保存。默认可用面容 ID 解锁，也可使用密码。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)

            SecureField("设置密码", text: $password)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal)
            SecureField("再次输入密码", text: $confirmPassword)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal)

            if let setupError {
                Text(setupError).font(.caption).foregroundStyle(.red)
            }

            Button {
                createVault()
            } label: {
                Text("创建并启用").font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(14)
            }
            .buttonStyle(.borderedProminent).tint(.orange)
            .padding(.horizontal)
            .disabled(password.count < 4)

            Spacer()
        }
    }

    // MARK: - 解锁

    private var unlockView: some View {
        VStack(spacing: 24) {
            Spacer()
            Image(systemName: "lock.fill")
                .font(.system(size: 60))
                .foregroundStyle(.orange)

            if settings.unlockMethod == .faceID {
                Button {
                    Task { await faceUnlock() }
                } label: {
                    Label("使用\(BiometricAuth.biometricName)解锁", systemImage: "faceid")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(14)
                }
                .buttonStyle(.borderedProminent).tint(.orange)
                .padding(.horizontal)

                Button("改用密码") {
                    settings.unlockMethod = .password
                }
                .font(.subheadline)
            } else {
                SecureField("输入密码", text: $password)
                    .textFieldStyle(.roundedBorder)
                    .padding(.horizontal)
                Button {
                    passwordUnlock()
                } label: {
                    Text("解锁").font(.headline)
                        .frame(maxWidth: .infinity).padding(14)
                }
                .buttonStyle(.borderedProminent).tint(.orange)
                .padding(.horizontal)
                Button("改用\(BiometricAuth.biometricName)") {
                    settings.unlockMethod = .faceID
                }
                .font(.subheadline)
            }

            if let unlockError {
                Text(unlockError).font(.caption).foregroundStyle(.red)
            }
            Spacer()
        }
    }

    // MARK: - 已解锁

    private var unlockedView: some View {
        List {
            Section {
                Button {
                    showImporter = true
                } label: {
                    Label("导入视频到加密文件夹", systemImage: "square.and.arrow.down")
                }
            }
            if library.vaultVideos.isEmpty {
                ContentUnavailableView("文件夹为空", systemImage: "lock.open")
            } else {
                ForEach(library.vaultVideos) { item in
                    VideoRow(item: item) { playing = item }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) { library.delete(item) } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                        .swipeActions(edge: .leading) {
                            Button {
                                do { try library.moveToPlain(item) }
                                catch { library.errorMessage = error.localizedDescription }
                            } label: {
                                Label("移出", systemImage: "lock.open")
                            }
                            .tint(.blue)
                        }
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("锁定") { crypto.lock() }
            }
        }
        .fullScreenCover(item: $playing) { item in
            PlayerScreen(item: item) { playing = nil }
        }
    }

    // MARK: - 动作

    private func createVault() {
        guard password == confirmPassword else {
            setupError = "两次密码不一致"
            return
        }
        guard password.count >= 4 else {
            setupError = "密码至少 4 位"
            return
        }
        do {
            try crypto.configure(password: password)
            password = ""
            confirmPassword = ""
            setupError = nil
            settings.unlockMethod = .faceID
        } catch {
            setupError = error.localizedDescription
        }
    }

    private func passwordUnlock() {
        do {
            try crypto.unlock(password: password)
            password = ""
            unlockError = nil
        } catch {
            unlockError = error.localizedDescription
        }
    }

    private func faceUnlock() async {
        do {
            let context = try await BiometricAuth.evaluate(reason: "解锁加密视频文件夹")
            try crypto.unlockWithBiometry(context: context)
            await MainActor.run { unlockError = nil }
        } catch {
            await MainActor.run { unlockError = error.localizedDescription }
        }
    }
}
