# VideoVault — iOS 本地加密视频播放器

一个参考开源播放器（VLC / KMPlayer / iina）手势体系设计的本地视频播放器，采用 SwiftUI + AVFoundation + CryptoKit，页面风格对齐 iOS 27（Liquid Glass 观感，纯系统控件），支持浅色/深色自适应与手动切换。

## 功能

- **本地视频库**：使用 App 自带文件夹（`Documents/Videos`），可在「文件」App 中拖入视频，也可 App 内导入。
- **加密文件夹**：
  - AES-256-GCM 加密存储（`.vvenc`），主密钥存系统钥匙串。
  - **默认面容 ID 解锁**，可切换密码解锁；首次使用设置密码。
  - 视频可在普通库与加密库间双向移动，支持修改密码、重置、锁定。
- **播放器手势**：
  - 左侧上下滑 → 调亮度
  - 右侧上下滑 → 调媒体音量
  - 左右滑动 → 前进/后退（进度随滑动比例变化）
  - 双击 → 播放/暂停；捏合 → 倍速
  - 返回时默认开启**画中画（PiP）**继续播放
  - 进度条、倍速面板、±10 秒、循环播放、记住进度、锁定、HUD 提示
- **字幕与音轨**：
  - 内嵌字幕轨切换（AVMediaSelectionGroup，随画中画原生渲染）
  - 外挂字幕：自动查找视频同目录 `.srt` / `.vtt` 文件，与视频同名时自动启用
  - 字幕编码自适应：UTF-8 / UTF-16 / GB18030 回退；字号可在设置中调整
  - 多音轨视频可切换语言音轨
- **播放状态反馈**：缓冲加载指示、播放失败面板（支持一键重试）
- **页面风格**：跟随系统浅色/深色自动切换，也可在设置中手动指定。
- **设置页**：解锁方式、亮度/音量/快进灵敏度、画中画、手势开关、缓存清理等。

## 目录结构

```
VideoVault/
├── VideoVault.xcodeproj/project.pbxproj
└── VideoVault/
    ├── App/        # 入口、主题、设置
    ├── Models/     # 数据模型、视频库
    ├── Crypto/     # 加密、钥匙串、生物识别
    ├── Player/     # 播放器、手势、画中画、音量
    ├── Views/      # 界面
    └── Info.plist
```

## 构建未签名 IPA

> 生成 IPA 需要 Apple 的 Xcode（包含 iOS SDK 和 Swift 编译器）。当前工作环境是 **Windows，无 Swift / Xcode / clang**，因此无法在此直接编译出可安装的 IPA。请在 **Mac + Xcode** 上执行：

```bash
cd VideoVault
chmod +x build_unsigned_ipa.sh
./build_unsigned_ipa.sh
```

产物：`output/VideoVault-unsigned.ipa`（未签名）。

- 若要用 `xcodebuild` 需先安装命令行工具：`xcode-select --install`。
- 未签名 IPA 不能直接安装到未越狱设备，需要自行签名（个人证书 / AltStore / Sideloadly 等）后安装。
- Bundle ID：`com.videovault.app`；部署目标 iOS 17.0+（兼容 iOS 27）。

也可直接用 Xcode 图形界面：打开 `VideoVault.xcodeproj` → 选择目标设备为 "Any iOS Device" → Product → Archive → Distribute → Save as IPA（选择无签名/自行签名）。

## 说明

- `generate_pbxproj.py` 用于生成/修复 `project.pbxproj`，正常情况下无需改动；若新增/删除 `.swift` 文件，重新运行 `python3 generate_pbxproj.py` 即可。
- 大视频解密到临时目录后播放，播放结束/退出会写入进度；可在设置中清理缓存。
