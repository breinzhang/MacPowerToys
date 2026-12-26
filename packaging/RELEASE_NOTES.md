# MacPowerToys 0.2.0 (Build 2)

Apple Silicon (arm64) and macOS 26.0+ only. Intel Macs, Rosetta, and earlier macOS versions are not supported.

## What's New

- **Screen Capture (`MacPowerToysScreenCapture`)**: Multi-display frozen area capture with `SCShareableContent` window snapping, 8-handle resize, 1px/10px keyboard nudge, Retina 2x native export, and PixPin-style interactions.
- **Vector Annotation Toolbar**: Rectangle, arrow, freehand brush, pixelate/blur mosaic (brush and rectangle modes), inline text, selection drag/delete, and undo/redo shared across area capture and the long-image editor.
- **Vertical Scrolling Capture**: Hybrid auto-scroll and manual wheel control, Accessibility fallback, sticky header/footer filtering, overlap-loss recovery prompts, 20,000px default height cap, live side preview, and a standalone scrollable/zoomable long-image editor.
- **Pin-to-Screen**: Floating pinned image windows (`⌘P` or toolbar button) supporting drag, scroll zoom, Option+scroll opacity adjustment, double-click 100% reset, and right-click context menu deletion.

## Install & First Launch

1. Verify Apple Silicon and macOS 26.0+ in About This Mac. Use a single installation channel to avoid multiple copies.
2. Direct download: download `MacPowerToys-0.2.0-arm64.zip` and `MacPowerToys-0.2.0-arm64.zip.sha256` from the [v0.2.0 release](https://github.com/breinzhang/MacPowerToys/releases/tag/v0.2.0), verify checksum, unzip, and move `MacPowerToys.app` to `/Applications`:

```sh
shasum -a 256 -c MacPowerToys-0.2.0-arm64.zip.sha256
```

3. Homebrew tap (`breinzhang/homebrew-apps`):

```sh
brew install --cask breinzhang/apps/macpowertoys
# or upgrade from 0.1.0:
brew upgrade --cask macpowertoys
```

4. Both channels keep the quarantine attribute. This build is ad hoc signed without a paid Developer ID certificate or Apple notarization. On first launch, after verifying source and checksum, open System Settings -> Privacy & Security and choose Open Anyway for MacPowerToys ([Apple Support](https://support.apple.com/en-us/102445)).

---

# MacPowerToys 0.2.0（构建 2）

仅支持 Apple Silicon M 系列、arm64 和 macOS 26.0 及以上。Intel、Rosetta 和早期系统不受支持。兼容性与服务配置说明见 [COMPATIBILITY.md](COMPATIBILITY.md)。

## 新增功能

- **区域截图**：支持多显示器冻结框选、窗口吸附、8 控点微调、键盘 1px/10px 精确移动及 Retina 2x 原生导出。
- **矢量标注工具栏**：提供矩形、箭头、自由画笔、像素化/模糊马赛克（画笔与矩形模式）、行内文字、选中拖拽/删除与撤销重做，在区域截图与长图编辑器中共用。
- **滚动长截图**：支持自动与手动混合滚动、辅助功能权限降级、吸顶/吸底过滤、拼接断层提示、默认 20,000px 高度上限、实时侧边预览与独立长图编辑器。
- **桌面贴图**：通过工具栏按钮或 `⌘P` 将截图置顶悬浮显示，支持拖拽、滚轮缩放、Option+滚轮调节透明度、双击恢复 100% 及右键删除。

## 安装与首次打开

1. 在“关于本机”核对芯片和系统。选择一个渠道，避免同时保留多个可启动副本。
2. 直接下载时，从 [v0.2.0 发布页](https://github.com/breinzhang/MacPowerToys/releases/tag/v0.2.0) 获取 MacPowerToys-0.2.0-arm64.zip 和 MacPowerToys-0.2.0-arm64.zip.sha256。在下载目录执行下列命令，确认结果为 OK 后解压，将 MacPowerToys.app 移到“应用程序”。摘要只能检测文件变化，请另行核实发布者和来源。校验失败时停止。ZIP 无法阻止不兼容的复制，请先检查再替换。

~~~sh
shasum -a 256 -c MacPowerToys-0.2.0-arm64.zip.sha256
~~~

3. 使用 Homebrew 时，同样要求 Apple Silicon 和 macOS 26.0 及以上。检查[自建 tap](https://github.com/breinzhang/homebrew-apps) 的内容和信任提示，再决定是否继续。该渠道使用同一 ZIP，不承诺 Homebrew 官方收录。拒绝信任或无法检查兼容性时停止。

~~~sh
brew install --cask breinzhang/apps/macpowertoys
~~~

4. 两个渠道都保留隔离属性。本版采用 ad hoc 签名，没有付费 Developer ID 签名和 Apple 公证。首次打开可能遭系统拦截。仅在确认来源可信、文件完整且系统允许时，尝试打开后进入“系统设置 → 隐私与安全性”，针对 MacPowerToys 选择“仍要打开”并确认，参见 [Apple 官方指引](https://support.apple.com/en-us/102445)。提示恶意软件、文件损坏或受管理策略限制时停止。

## 权限和限制

按使用的功能授权。辅助功能用于读取选区、定向写入与滚动截图自动滚轮控制，屏幕录制用于截图识别、区域截图与滚动截图，麦克风用于语音输入和录音，通知用于番茄钟提醒。拒绝授权时相应功能受限。密码框或无法确认目标的控件可能无法回填。服务 API Key 默认保存于本机 0600 私有目录，翻译、语音识别、润色和录音转写需要自行配置服务，启用远程服务前确认文字或音频的接收方。无内置模型、自动更新或云同步。

## 升级、回退与卸载

- 升级前退出旧版，保留上次验证的安装包并备份非敏感配置和番茄钟快照。检查兼容性后替换应用，或执行 brew upgrade --cask macpowertoys。不兼容时保留旧版。首次启动检查配套备份及迁移结果，核对规则、热键、各模块设置、保存目录和暂停进度，确认计时没有自动续跑。复查通知等授权和钥匙串访问，必要时逐项重新授权或录入，勿导出密钥。
- 如需回退到 v0.1.0，先预览数据影响并退出新版。Homebrew 用户先确认解除管理并执行 brew uninstall --cask macpowertoys。恢复上个已验证的应用及同一版本的配置与计时备份，避免旧版覆盖未知格式，复查权限和进度。恢复 tap 管理前退出并移走手动安装的副本，再按上文安装。
- 卸载默认保留数据。确认后退出并移除应用，或执行 brew uninstall --cask macpowertoys。若需清理，卸载前进入“通用设置 → 清理本机数据”，核对路径、凭证数量和影响，逐项选择配置、番茄钟进度与今日计数、各版本备份并再次确认。配置凭证随配置移除。保留的备份可能含旧进度。不会清理用户音频、转写稿、外部服务、模型或服务自身凭证。
