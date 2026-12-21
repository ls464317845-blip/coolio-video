import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var theme: ThemeManager
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var crypto: CryptoManager
    @EnvironmentObject private var library: VideoLibrary

    @State private var oldPassword = ""
    @State private var newPassword = ""
    @State private var message: String?
    @State private var showPrivate = false
    @State private var showFolderPicker = false

    var body: some View {
        List {
            // MARK: 外观
            Section("外观") {
                GlassSegmentedPicker(
                    title: "页面风格",
                    selection: $theme.mode,
                    label: { $0.title },
                    icon: { icon(for: $0) }
                )
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                Text("默认跟随系统，自动切换浅色/深色，也可手动指定。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            // MARK: 私密文件夹
            Section("私密文件夹") {
                NavigationLink { VaultView() } label: {
                    Label("打开私密文件夹", systemImage: "lock.shield.fill")
                }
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
            }

            // MARK: 文件夹
            Section("文件夹") {
                Button { showFolderPicker = true } label: {
                    Label("添加授权文件夹", systemImage: "folder.badge.plus")
                }
                ForEach(library.authorizedFolders) { folder in
                    HStack {
                        Image(systemName: "externaldrive.connected.to.line.below.fill").foregroundStyle(.blue)
                        Text(folder.name).lineLimit(1)
                        Spacer()
                        Button(role: .destructive) { library.removeAuthorizedFolder(folder) } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.plain)
                    }
                }
                Button("刷新所有文件夹") { library.refresh(); message = "已刷新" }
                Text("App 自带文件夹：\(library.videosURL.lastPathComponent)/")
                    .font(.caption).foregroundStyle(.secondary)
            }

            // MARK: 播放
            Section("播放") {
                Toggle("返回时开启画中画", isOn: $settings.pipOnExit)
                Toggle("自动隐藏控制层", isOn: $settings.autoHideControls)
                Toggle("记住播放进度", isOn: $settings.rememberProgress)
                Toggle("循环播放", isOn: $settings.loopPlayback)
                VStack(alignment: .leading) {
                    Text("默认倍速：\(formatSpeed(settings.defaultSpeed))x")
                    Slider(value: $settings.defaultSpeed, in: 0.5...3.0, step: 0.25)
                }
                Text("手势默认生效：左侧上下调亮度、右侧上下调音量、左右滑动调进度、双击播放/暂停。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            // MARK: 关于
            Section("关于") {
                HStack { Text("版本"); Spacer(); Text("1.1").foregroundStyle(.secondary) }
                HStack { Text("加密"); Spacer(); Text("AES-256-GCM").foregroundStyle(.secondary) }
                Button("清理播放缓存") { library.clearTemporaryFiles(); message = "缓存已清理" }
            }
        }
        .navigationTitle("设置")
        .fileImporter(
            isPresented: $showFolderPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { library.authorizeFolder(url) }
            case .failure(let error):
                library.errorMessage = error.localizedDescription
            }
        }
        .alert("提示", isPresented: Binding(
            get: { message != nil },
            set: { if !$0 { message = nil } }
        )) { Button("好", role: .cancel) {} } message: { Text(message ?? "") }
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
            oldPassword = ""; newPassword = ""
            message = "密码已修改"
        } catch {
            message = error.localizedDescription
        }
    }
}
