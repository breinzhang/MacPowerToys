<div align="center">
  <img src="assets/icon.png" alt="MacPowerToys 图标" width="112" height="112" />
  <h1>MacPowerToys</h1>
  <p>面向 Apple Silicon Mac 的原生菜单栏效率工具套件，使用 Swift 6、SwiftUI 与 AppKit 构建。</p>
  <p>
    <a href="README.md">English</a> | <strong>简体中文</strong>
  </p>
  <p>
    <img src="https://img.shields.io/badge/macOS-26.0%2B-000000?style=flat-square&logo=apple" alt="macOS 26.0+" />
    <img src="https://img.shields.io/badge/Apple%20Silicon-仅%20arm64-FF8A24?style=flat-square" alt="Apple Silicon arm64" />
    <img src="https://img.shields.io/badge/Swift-6-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 6" />
    <img src="https://img.shields.io/badge/签名-ad%20hoc-6E7681?style=flat-square" alt="ad hoc 签名" />
  </p>
</div>

MacPowerToys 将六项可独立开关的原生工具集成于 macOS 菜单栏中。未配置任何 AI 服务时，应用输入法自动切换、系统监控与番茄钟均可离线正常使用。

## 界面预览

<table>
  <tr>
    <td align="center" width="50%">
      <img src="assets/menu-bar.png" alt="菜单栏主面板" />
      <br />
      <sub><b>菜单栏主面板</b> — 最近 60 秒 CPU/内存/GPU 趋势与前十进程</sub>
    </td>
    <td align="center" width="50%">
      <img src="assets/pomodoro-hud.png" alt="赛博朋克番茄钟 HUD" />
      <br />
      <sub><b>番茄钟表盘</b> — 四态赛博朋克极简 HUD 与 28 段激光进度轨</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="assets/ocr-translate.png" alt="区域 OCR 与翻译" />
      <br />
      <sub><b>区域 OCR 与翻译</b> — 单屏临时冻结可调选框与本机 Vision 识别</sub>
    </td>
    <td align="center" width="50%">
      <img src="assets/voice-capsule.png" alt="按住说话语音输入" />
      <br />
      <sub><b>语音输入</b> — 96×22 原生 Liquid Glass 微胶囊与原光标实时增量写入</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="assets/recording.png" alt="独立长录音" />
      <br />
      <sub><b>独立录音</b> — 分段录制原子合成 m4a，先保存再询问转写与润色</sub>
    </td>
    <td align="center" width="50%">
      <img src="assets/ai-settings.png" alt="统一 AI 服务配置" />
      <br />
      <sub><b>统一 AI 服务配置</b> — 五角色完全隔离与纯原生 macOS 控件</sub>
    </td>
  </tr>
</table>

## 核心功能

| 功能模块 | 说明 | 默认快捷键 |
| --- | --- | --- |
| **应用输入法** | 按应用 Bundle ID 自动匹配已启用输入源，同时保留同一应用实例内的手动切换结果。 | 切入应用自动触发 |
| **系统监控** | 展示最近 60 秒整机 CPU、内存与 GPU 趋势、CPU 前十进程摘要、完整进程表与普通应用两步确认安全退出。 | 菜单栏面板查看 |
| **划词与区域 OCR 翻译** | 安全读取可读选区，或临时冻结单屏通过可调选框执行本机 Apple Vision 识别并翻译。 | 选文 `⌃⌥T` / 区域 OCR `⌃⌥O` |
| **语音输入** | 按住说话，在 Dock 上方居中显示 96×22 玻璃微胶囊，实时增量直写原光标处并支持松开后单次润色。 | 按住 `⌃⌥D` |
| **独立录音** | 分段录制可恢复 CAF 片段并原子合成 `.m4a`，先保存音频再询问是否转写润色输出至 `.txt` 或剪贴板。 | 启停 `⌃⌥R` |
| **番茄钟** | 基于 `SuspendingClock` 单调计时、赛博朋克极简 HUD、锁屏保守冻结、原子快照恢复与可选静默通知。 | 菜单栏入口 |

## 系统要求

- **芯片**：仅支持 Apple Silicon（M 系列，纯 `arm64` 架构），不提供 Intel 或 Universal 构建，不依赖 Rosetta。
- **系统**：macOS 26.0 及以上。
- **外部 AI 服务**：不内置推理引擎或模型权重，无应用内自动更新、无遥测或云同步。

## 安装方式

请二选一安装，避免在系统中同时保留多个可启动副本。安装前请在「关于本机」确认设备为 Apple Silicon 且系统为 macOS 26.0 及以上。

### 方式一：通过 Homebrew 安装（推荐）

本项目通过自建 tap（[`breinzhang/homebrew-apps`](https://github.com/breinzhang/homebrew-apps)）分发，下载资产与 GitHub Releases 保持一致，不承诺 Homebrew 官方收录：

```sh
brew install --cask breinzhang/apps/macpowertoys
```

安装过程中 Homebrew 会提示信任该第三方 tap 与 cask，请核对仓库名称后再继续。

### 方式二：通过 GitHub Releases 直接下载

1. 前往 [GitHub Releases](https://github.com/breinzhang/MacPowerToys/releases) 下载对应版本的 `MacPowerToys-<version>-arm64.zip` 与同名校验文件 `MacPowerToys-<version>-arm64.zip.sha256`。
2. 在下载目录校验文件完整性，确认输出为 `OK`：

```sh
shasum -a 256 -c MacPowerToys-<version>-arm64.zip.sha256
```

3. 校验通过后解压，并将 `MacPowerToys.app` 移入「应用程序」目录。

## 首次启动被系统拦截时的打开说明

> [!IMPORTANT]
> **首次启动触发 Gatekeeper 拦截属于预期现象**
>
> 本项目长期采用本地 **ad hoc 签名**发布，未使用付费 Apple Developer ID 签名与 Apple 公证。GitHub Releases 与 Homebrew 两个渠道均保留 macOS 隔离属性，因此在**首次启动**或**升级至新版本后首次启动**时，系统会弹出拦截提示（例如：“未打开 MacPowerToys.app，Apple 无法验证其是否包含可能危害 Mac 安全或泄漏隐私的恶意软件”）。

请**不要**关闭系统 Gatekeeper 防护。在确认安装包来自本仓库官方 Releases 页面或 `breinzhang/homebrew-apps` 且 SHA-256 校验通过后，按 [Apple 官方指引](https://support.apple.com/en-us/102445)执行以下步骤单独批准打开：

1. 在「应用程序」中双击 `MacPowerToys.app` 尝试打开；出现拦截提示后点击**完成**（不要点击「移到废纸篓」）。
2. 打开**系统设置** → **隐私与安全性**，向下滚动到**安全性**区域。
3. 在「已阻止使用 MacPowerToys.app，因为来自身份不明的开发者」提示旁，点击**仍要打开**。
4. 在弹出的二次确认对话框中再次点击**仍要打开**，并输入管理员密码或使用触控 ID 验证，随后应用即可正常启动。

> [!WARNING]
> 若系统提示应用已损坏、被组织管理策略禁止打开，或 SHA-256 校验和不匹配，请立即停止打开。

> [!NOTE]
> **升级后的提示**：由于每次 ad hoc 构建的签名哈希（CDHash）都会变化，升级新版后首次打开时可能需要再次执行一次上述「仍要打开」操作；若部分系统权限（辅助功能、屏幕录制、麦克风、通知）或钥匙串访问因签名变化失效，按系统提示重新授权即可。

## 权限与隐私说明

- **按需授权**：首次启动不会批量索权，仅在使用对应能力时按需申请辅助功能、屏幕录制、麦克风或可选通知权限；拒绝某项权限不影响其他独立模块运行。
- **五角色独立 AI 配置**：划词翻译、语音识别、语音润色、录音识别与录音润色五个角色的配置与登录钥匙串凭证完全隔离，无静默自动回退。
- **严格网络边界**：仅字面回环地址 `127.0.0.1` 与 `[::1]` 允许 HTTP（直连不走系统代理）；所有远程地址强制 HTTPS 且必填 API Key，拒绝 HTTP 重定向，日志绝不输出明文密钥或用户内容。
- **媒体本地化保护**：OCR 临时截图与语音输入临时音频仅在内存中处理，不落盘、不私自上传；独立录音仅写入用户选定目录，且绝不纳入本机数据清理范围。

## 升级、回退与卸载

- **升级**：升级前先退出正在运行的旧版，再执行 `brew upgrade --cask macpowertoys` 或手动替换「应用程序」中的 `.app`。新版首次启动会自动成组备份原有配置与番茄钟快照，暂停中的计时进度不会自动续跑。
- **回退**：先退出新版；Homebrew 用户先执行 `brew uninstall --cask macpowertoys` 解除管理，再安装上一个已验证的 ZIP 并按需恢复对应版本的配置备份。
- **卸载与清理**：直接移走 `MacPowerToys.app` 或执行 `brew uninstall --cask macpowertoys` 默认保留本机数据。如需清理应用配置、番茄钟进度与各版备份，卸载前进入应用内「通用设置 → 清理本机数据」逐项勾选并二次确认；清理不会触及你保存的录音音频、转写文本或外部 AI 服务数据。

## 从源码构建

需要 Apple Silicon Mac、macOS 26.0 及以上与 Xcode 27.3（Swift 6）：

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
scripts/build-app.sh
```

Release 构建产物位于 `build/Build/Products/Release/MacPowerToys.app`。如需完整构建、逐文件校验 Mach-O 架构并生成候选 ZIP、`.sha256` 与清单：

```sh
scripts/package-release.sh /tmp/macpowertoys-release
```

## 目录结构

```text
Sources/
  Core/          # 纯 Swift 6 模型、SettingsStore、LifecycleCoordinator、AIServiceClient（零 AppKit 依赖）
  AppShell/      # 双 NSStatusItem、非激活主面板、七栏原生设置、Carbon 全局热键
  InputMethod/   # 按应用 Bundle ID 规则、TIS 输入源枚举与防抖切换
  Monitor/       # Mach/libproc/IOAccelerator 采样、进程表与两步确认安全退出
  Translation/   # 安全选区读取、单屏冻结 OCR 选框与译文浮窗
  Dictation/     # 96×22 玻璃微胶囊、滚动短窗识别、单次润色与受控 AX 目标
  Pomodoro/      # SuspendingClock 计时会话、原子快照、赛博朋克 HUD 与静默通知
  Recording/     # CAF 分段录制、原子 m4a 合成、可选转写与防覆盖输出
Tests/           # 真实依赖 Swift Testing 测试套件（禁用 Mock）
```
