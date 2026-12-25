# MacPowerToys 0.1.0（构建 1）

仅支持 Apple Silicon M 系列、arm64 和 macOS 26.0 及以上。Intel、Rosetta 和早期系统不受支持。兼容性与服务配置说明见 [COMPATIBILITY.md](COMPATIBILITY.md)。

## 安装与首次打开

1. 在“关于本机”核对芯片和系统。选择一个渠道，避免同时保留多个可启动副本。
2. 直接下载时，从 [v0.1.0 发布页](https://github.com/breinzhang/MacPowerToys/releases/tag/v0.1.0) 获取 MacPowerToys-0.1.0-arm64.zip 和 MacPowerToys-0.1.0-arm64.zip.sha256。在下载目录执行下列命令，确认结果为 OK 后解压，将 MacPowerToys.app 移到“应用程序”。摘要只能检测文件变化，请另行核实发布者和来源。校验失败时停止。ZIP 无法阻止不兼容的复制，请先检查再替换。

~~~sh
shasum -a 256 -c MacPowerToys-0.1.0-arm64.zip.sha256
~~~

3. 使用 Homebrew 时，同样要求 Apple Silicon 和 macOS 26.0 及以上。检查[自建 tap](https://github.com/breinzhang/homebrew-apps) 的内容和信任提示，再决定是否继续。该渠道使用同一 ZIP，不承诺 Homebrew 官方收录。拒绝信任或无法检查兼容性时停止。

~~~sh
brew install --cask breinzhang/apps/macpowertoys
~~~

4. 两个渠道都保留隔离属性。本版采用 ad hoc 签名，没有付费 Developer ID 签名和 Apple 公证。首次打开可能遭系统拦截。仅在确认来源可信、文件完整且系统允许时，尝试打开后进入“系统设置 → 隐私与安全性”，针对 MacPowerToys 选择“仍要打开”并确认，参见 [Apple 官方指引](https://support.apple.com/en-us/102445)。提示恶意软件、文件损坏或受管理策略限制时停止。

## 权限和限制

按使用的功能授权。辅助功能用于读取选区和定向写入，屏幕录制用于截图识别，麦克风用于语音输入和录音，通知用于番茄钟提醒。拒绝授权时相应功能受限。密码框或无法确认目标的控件可能无法回填。服务 API Key 默认保存于本机 0600 私有目录，翻译、语音识别、润色和录音转写需要自行配置服务，启用远程服务前确认文字或音频的接收方。无内置模型、自动更新或云同步。

## 升级、回退与卸载

- 升级前退出旧版，保留上次验证的安装包并备份非敏感配置和番茄钟快照。检查兼容性后替换应用，或执行 brew upgrade --cask macpowertoys。不兼容时保留旧版。首次启动检查配套备份及迁移结果，核对规则、热键、各模块设置、保存目录和暂停进度，确认计时没有自动续跑。复查通知等授权和钥匙串访问，必要时逐项重新授权或录入，勿导出密钥。
- 首版暂无历史正式包。后续回退前预览数据影响，确认后退出新版。Homebrew 用户先确认解除管理并执行 brew uninstall --cask macpowertoys。恢复上个已验证的应用及同一版本的配置与计时备份，避免旧版覆盖未知格式，复查权限和进度。恢复 tap 管理前退出并移走手动安装的副本，再按上文安装。
- 卸载默认保留数据。确认后退出并移除应用，或执行 brew uninstall --cask macpowertoys。若需清理，卸载前进入“通用设置 → 清理本机数据”，核对路径、凭证数量和影响，逐项选择配置、番茄钟进度与今日计数、各版本备份并再次确认。配置凭证随配置移除。保留的备份可能含旧进度。不会清理用户音频、转写稿、外部服务、模型或服务自身凭证。
