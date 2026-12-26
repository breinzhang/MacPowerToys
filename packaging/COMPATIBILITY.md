# 0.2.0（构建 2）兼容性草稿

## 构建与冻结

2026-12-21 核对 [Apple 开发者发布记录](https://developer.apple.com/news/releases/) 与 [Homebrew 正式发布](https://github.com/Homebrew/brew/releases/tag/7.0.21)。Xcode 27.3 27C47、macOS SDK 27.3、随附 Apple Swift 6.4.4，Swift 6 模式，Release，arm64，最低 macOS 26.0。系统框架随 SDK 和操作系统提供。项目仅引用本地模块，无第三方随包依赖及对应许可证，无外部 SwiftPM 锁文件。新增依赖后须更新锁文件、清单与许可证。

在干净提交运行 scripts/package-release.sh 并传入空目录。保留 manifest.json、ZIP、同名 .sha256 和 Casks/macpowertoys.rb。清单记录实际输入。Homebrew 正式基线为 7.0.21，本机 7.0.21-178-g8818766 不符合 B2。渲染副本仅供排练，不能证明远端摘要。

冻结前重新核对正式版本、发布日期、tag 和提交，排除预发布和开发分支，核对源码、构建号、依赖锁、许可证和归档摘要。缺项或漂移须重建并重跑受影响验收。冻结后上游更新留到下一候选，安全阻断则作废重建。发布前展示目标仓库、命令和差异并取得确认。先发布不可变版本资产，回读重算摘要一致后再经确认更新 tap。禁止覆盖同版本资产。

## 实机矩阵

| 环境 | ZIP 和自建 tap 验收项 | 状态 |
| --- | --- | --- |
| Apple Silicon，macOS 26 和最新正式版 27.3 | 各两个干净标准账户，无 Rosetta，Safari 隔离、tap 信任、首次批准、全模块、升级、回退及卸载 | 待 D02 |
| Intel Mac、macOS 15 Apple Silicon | 拒绝安装、启动和升级，保留旧版及目录 | 待 D02，首版无可运行旧版时升级不适用 |
| 本机 macOS 27.2.1 | 构建、签名与解包检查 | 仅供排练 |

使用两个实际构建复核配置与计时快照配套备份、进度不自动续跑、钥匙串和权限变化。分账户允许和拒绝通知，检查撤销、再次启用、单次投递及旧通知隔离。记录用户端 brew 版本，无需强制更新。校验失败、权限误操作、数据损坏、隐私泄漏或无法恢复旧版均阻断发布。

## 外部 AI 服务

分别配置翻译、识别、润色和录音转写所需的服务与模型。基础地址示例为 http://127.0.0.1:8000/v1 或 https://ai.example.com/v1，后者仅示意。不要重复添加接口路径。远程使用 HTTPS，先核对接收方并授权，再在应用中录入所需凭证。模型 ID 以服务实际提供值为准。

| 相对接口 | 输入与响应 |
| --- | --- |
| GET /models | 查询模型列表，读取 data 中的 id |
| POST /chat/completions | JSON 的 model 与 messages，返回 choices 中的消息文本 |
| POST /audio/transcriptions | multipart/form-data 的 model 和 WAV file，返回 JSON text，流式服务另测 SSE |

待分别验证未配置时的离线行为、本机回环服务和已获准远程服务。逐项记录服务版本、模型 ID、接口响应、拒绝授权、离线流量及日志脱敏结果。服务与模型由用户管理，不参与应用构建和版本冻结。不得打包权重、推理服务、凭证或测试音频。
