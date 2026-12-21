import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var theme: ThemeManager
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var crypto: CryptoManager
    @EnvironmentObject private var library: VideoLibrary

    @State private var oldPassword = ""
    @State private var newPassword = ""
    @State private var message: String?

    var body: some View {
        List {
            // MARK: 外观
            Section("外观") {
                Picker("页面风格", selection: $theme.mode) {
                    ForEach(ThemeMode.allCases) { mode in
                        Label(mode.title, systemImage: icon(for: mode)).tag(mode)
                    }
                }
                .pickerStyle(.inline)
                Text("默认跟随系统，可在浅色/深色间自动切换，也可手动指定。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            // MARK: 安全
            Section("安全") {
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
                            SecureField("新密码", text: $newPassword)
                            Button("确认修改") { changePassword() }
                                .disabled(oldPassword.isEmpty || newPassword.count < 4)
                        }
                        .navigationTitle("修改密码")
                    }
                    Button(role: .destructive) {
                        crypto.resetVault()
                        library.deleteAll(inVault: true)
                        message = "加密文件夹已重置，其中的视频已删除"
                    } label: {
                        Label("重置加密文件夹", systemImage: "trash")
                    }
                }
            }

            // MARK: 播放器手势
            Section("播放器手势") {
                Toggle("左侧上下滑调亮度", isOn: $settings.brightnessGesture)
                Toggle("右侧上下滑调音量", isOn: $settings.volumeGesture)
                Toggle("左右滑动快进/快退", isOn: $settings.seekGesture)
                Toggle("双击播放/暂停", isOn: $settings.doubleTapPlayPause)
                SliderRow(title: "亮度灵敏度", value: $settings.brightnessSensitivity, range: 0.3...2.5)
                SliderRow(title: "音量灵敏度", value: $settings.volumeSensitivity, range: 0.3...2.5)
                SliderRow(title: "快进灵敏度", value: $settings.seekSensitivity, range: 0.3...2.5)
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
            }

            // MARK: 文件
            Section("文件") {
                Text("App 自带文件夹：\(library.videosURL.lastPathComponent)/ 与 \(library.vaultURL.lastPathComponent)/")
                    .font(.caption).foregroundStyle(.secondary)
                Button("清理播放缓存") { library.clearTemporaryFiles(); message = "缓存已清理" }
            }

            Section("关于") {
                HStack { Text("版本"); Spacer(); Text("1.0").foregroundStyle(.secondary) }
                HStack { Text("加密"); Spacer(); Text("AES-256-GCM").foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("设置")
        .alert("提示", isPresented: Binding(
            get: { message != nil },
            set: { if !$0 { message = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(message ?? "")
        }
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

private struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>

    var body: some View {
        VStack(alignment: .leading) {
            Text("\(title) \(value, specifier: "%.1f")")
            Slider(value: $value, in: range, step: 0.1)
        }
    }
}
