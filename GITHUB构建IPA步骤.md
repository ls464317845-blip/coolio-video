# 通过 GitHub 云端免费构建 IPA

这台机器是 Windows,没有苹果编译器,无法在这里产出 IPA。下面用 GitHub 提供的**免费 Mac 云主机**编译,你只需点几下,全程不用装 Xcode。

## 准备

- 一个 GitHub 账号(免费注册:https://github.com/signup)
- 下载好的 `VideoVault-GitHub.zip`

## 步骤

### 1. 新建仓库
打开 https://github.com/new
- Repository name: 填 `videovault`(任意)
- 选 **Private** 或 Public 都行
- **不要**勾选 "Add a README file"
- 点 **Create repository**

### 2. 上传工程
在新建好的仓库页面:
- 点 **uploading an existing file**(或 "Add file" → "Upload files")
- 把 `VideoVault-GitHub.zip` **解压**,把解压出来的**全部内容**拖进去
  - 正确结果:仓库根目录能直接看到 `VideoVault.xcodeproj`、`VideoVault` 文件夹、`build_unsigned_ipa.sh`、`.github` 文件夹
  - ⚠️ 注意:不要多套一层 `VideoVault` 文件夹
- 拉到页面底部,点 **Commit changes**

### 3. 触发构建
- 点仓库顶部的 **Actions** 标签
- 左侧列表里点 **Build Unsigned IPA**
- 右侧点 **Run workflow** → 绿色按钮 **Run workflow**
- 等待 2–5 分钟(首次可能更久)

### 4. 下载 IPA
- 构建完成后,点进这次的运行记录
- 页面下方 **Artifacts** 区域 → 下载 **VideoVault-unsigned**
- 解压后就是 `VideoVault-unsigned.ipa`

### 5. 安装到手机
未签名 IPA 不能直接装,任选一种签名工具:
- **Sideloadly** / **AltStore**(免费,用 Apple ID 签名,需电脑)
- 或你已有的开发者证书签名

签名后即可安装到 iPhone(iOS 17+)。

## 常见问题

- **Actions 里看不到 "Build Unsigned IPA"?** 确认 `.github/workflows/build-ipa.yml` 在仓库根目录,且第 2 步上传时没有多套一层文件夹。
- **构建失败?** 点进运行记录看日志,把报错发给我,我来修。
- **想要 iOS 27 的液态玻璃风格?** 打开 `.github/workflows/build-ipa.yml`,把 "Select Xcode 26" 那两行的注释去掉,再重新运行。
