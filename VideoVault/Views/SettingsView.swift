import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var theme: ThemeManager
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var crypto: CryptoManager
    @EnvironmentObject private var library: VideoLibrary
    @EnvironmentObject private var progress: PlaybackProgressStore

    @State private var oldPassword = ""
    @State private var newPassword = ""
    @State private var message: String?
    @State private var showFolderPicker = false

    var body: some View {
        List {
            vaultSection

            // MARK: 外观
            Section {
                GlassSegmentedPicker(
                    title: "页面风格",
                    selection: $theme.mode,
                    label: { $0.title },
                    icon: { icon(for: $0) }
                )
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                Text("默认跟随系统，自动切换浅色/深色，也可手动指定。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("外观")
            }

            // MARK: 隐私保护
            Section {
                Picker("默认解锁方式", selection: $settings.unlockMethod) {
                    ForEach(UnlockMethod.allCases) { method in
                        Text(method.title).tag(method)
                    }
                }
                .pickerStyle(.segmented)

                if crypto.isConfigured {
                    NavigationLink("修改密码") {
                        Form {
                            SecureField("当前密码", text: $oldPassword)
                            SecureField("新密码（至少 4 位）", text: $newPassword)
                            Button("确认修改") { changePassword() }
                                .disabled(oldPassword.isEmpty || newPassword.count < 4)
                        }
                        .navigationTitle("修改密码")
                    }
                    Button(role: .destructive) {
                        crypto.resetVault()
                        library.deleteAll(inVault: true)
                        message = "私密文件夹已重置，其中的视频已删除"
                    } label: {
                        Label("重置私密文件夹", systemImage: "trash")
                    }
                }
            } header: {
                Text("隐私保护")
            } footer: {
                Text("私密视频以 AES-256-GCM 加密保存，默认面容 ID 解锁，也可改用密码。")
            }

            // MARK: 文件夹
            Section {
                Button {
                    showFolderPicker = true
                } label: {
                    Label("添加授权文件夹", systemImage: "folder.badge.plus")
                }
                ForEach(library.authorizedFolders) { folder in
                    HStack {
                        Image(systemName: "externaldrive.connected.to.line.below.fill").foregroundStyle(.blue)
                        Text(folder.name).lineLimit(1)
                        Spacer()
                        Button(role: .destructive) {
                            library.removeAuthorizedFolder(folder)
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.plain)
                    }
                }
                Button("刷新所有文件夹") {
                    library.refresh()
                    message = "已在后台刷新"
                }
                Text("App 自带文件夹：文件 App / 我的 iPhone / XSPlayer / Videos")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("文件夹")
            }

            // MARK: 播放与进度
            Section {
                Toggle("切到后台自动画中画", isOn: $settings.autoPiPInBackground)
                Toggle("自动隐藏控制层", isOn: $settings.autoHideControls)
                Toggle("隐藏控制层后显示时间信息", isOn: $settings.showMiniStatusBar)
                Toggle("记住播放进度", isOn: $settings.rememberProgress)
                Toggle("循环播放", isOn: $settings.loopPlayback)
                VStack(alignment: .leading) {
                    Text("默认倍速：\(formatSpeed(settings.defaultSpeed))x")
                    Slider(value: $settings.defaultSpeed, in: 0.5...3.0, step: 0.25)
                }
                Picker("长按快进倍率", selection: $settings.longPressSpeed) {
                    ForEach([1.5, 2.0, 2.5, 3.0, 4.0], id: \.self) { value in
                        Text("\(formatSpeed(value))x").tag(value)
                    }
                }
                Text("长按播放键即以此倍率快播，屏幕上有角标与高亮提示，松开恢复原速。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button {
                    progress.clearAll()
                    message = "已清除全部播放记录"
                } label: {
                    Label("清除全部播放记录", systemImage: "clock.arrow.circlepath")
                }
                Text("每个视频的播放位置会自动保存，列表里显示进度，重新打开时从上次位置继续。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("播放与进度")
            } footer: {
                Text("播放时回到桌面自动进入画中画；点返回只退出播放。画中画还原会保持缩放、平移、亮度、音量与横竖屏。隐藏控制层后左上角显示剩余/总时长、右上角显示当前时间。长按播放键临时快播（倍率可在上方可设）。手势：左侧上下调亮度、右侧上下调音量、左右横滑进度、双指缩放/移动画面、双击播放暂停。")
            }

            // MARK: 关于
            Section("关于") {
                HStack {
                    Text("版本")
                    Spacer()
                    Text("1.4").foregroundStyle(.secondary)
                }
                HStack {
                    Text("加密")
                    Spacer()
                    Text("AES-256-GCM").foregroundStyle(.secondary)
                }
                Button("清理播放缓存") {
                    library.clearTemporaryFiles()
                    message = "缓存已清理"
                }
            }
        }
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { crypto.refresh() }
        .sheet(isPresented: $showFolderPicker) {
            FolderPicker(onPick: { url in
                library.authorizeFolder(url)
                showFolderPicker = false
            }, onReject: { reason in
                message = reason
                showFolderPicker = false
            }, onDismiss: {
                showFolderPicker = false
            })
            .ignoresSafeArea()
        }
        .alert("提示", isPresented: alertBinding) {
            Button("好", role: .cancel) {}
        } message: {
            Text(message ?? "")
        }
    }

    // MARK: - 私密文件夹入口（明确可见）

    private var vaultSection: some View {
        Section {
            NavigationLink {
                VaultView()
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color.orange.opacity(0.16))
                        Image(systemName: "lock.shield.fill")
                            .foregroundStyle(.orange)
                    }
                    .frame(width: 36, height: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("私密文件夹")
                            .font(.body.weight(.medium))
                        Text(vaultStatusText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("私密文件夹")
        } footer: {
            Text("点击进入私密文件夹：导入或管理加密视频。")
        }
    }

    private var vaultStatusText: String {
        if !crypto.isConfigured {
            return "未开启 · 点击创建密码并启用"
        }
        if crypto.isUnlocked {
            return "已解锁 · \(library.vaultVideos.count) 个视频"
        }
        return "已锁定 · 点击进入解锁"
    }

    private var alertBinding: Binding<Bool> {
        Binding(get: { message != nil }, set: { if !$0 { message = nil } })
    }

    private func icon(for mode: ThemeMode) -> String {
        switch mode {
        case .system: return "gearshape.2"
        case .light: return "sun.max"
        case .dark: return "moon"
        }
    }

    private func formatSpeed(_ value: Double) -> String {
        value == value.rounded() ? "\(Int(value))" : String(format: "%.2f", value)
    }

    private func changePassword() {
        do {
            try crypto.changePassword(old: oldPassword, new: newPassword)
            oldPassword = ""
            newPassword = ""
            message = "密码已修改"
        } catch {
            message = error.localizedDescription
        }
    }
}
