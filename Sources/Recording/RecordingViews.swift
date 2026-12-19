import MacPowerToysCore
import SwiftUI

public struct RecordingView: View {
    private let controller: RecordingController

    public init(controller: RecordingController) { self.controller = controller }

    public var body: some View {
        Group {
            switch controller.phase {
            case .idle: EmptyView()
            case .starting: ProgressView("准备录音")
            case .saving: ProgressView("正在保存")
            case .recording:
                HStack(spacing: 12) {
                    Image(systemName: "record.circle").foregroundStyle(.red).accessibilityLabel("正在录音")
                    Text(Duration.seconds(controller.duration).formatted(.time(pattern: .hourMinuteSecond)))
                        .monospacedDigit()
                    ProgressView(value: controller.level).frame(width: 72).accessibilityLabel("麦克风电平")
                    Text(controller.directory?.url.lastPathComponent ?? "").lineLimit(1)
                    Button("停止录音", systemImage: "stop.fill") { Task { await controller.stop() } }
                        .labelStyle(.iconOnly).help("停止录音")
                }
            default: card
            }
        }
        .padding()
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 10) {
            if controller.phase == .ask { Text("转为文字并润色？").font(.headline) }
            Text(controller.message)
            if let audio = controller.audio { reveal(audio) }
            switch controller.phase {
            case .ask:
                Text(controller.destinations ?? "请先配置录音识别与润色服务。").font(.caption)
                if controller.clipboard { warning }
                HStack {
                    Button("仅保存音频") { controller.dismiss() }.keyboardShortcut(.defaultAction)
                    Button(controller.destinations == nil ? "配置 AI 服务" : "转写并润色") { controller.convert() }
                }
            case .converting:
                ProgressView().controlSize(.small)
                Button("取消转换") { controller.dismiss() }
            case .recover:
                HStack {
                    Button("恢复录音") { Task { await controller.saveRecording() } }
                    Button("另存可读部分") { Task { await controller.saveRecording(elsewhere: true) } }
                    Button("稍后") { controller.dismiss() }
                }
            default:
                switch controller.delivery {
                case .file(let url): reveal(url)
                case .manual(let text):
                    warning
                    Button("手动复制") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    }
                case .unsaved(let text):
                    HStack {
                        Button("重试保存") { Task { await controller.saveText(text, elsewhere: false) } }
                        Button("另存") { Task { await controller.saveText(text, elsewhere: true) } }
                    }
                default: EmptyView()
                }
                if controller.phase == .failed { Button("录音设置") { controller.openSettings() } }
                Button("关闭") { controller.dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .frame(width: 360, alignment: .leading)
    }

    private var warning: some View {
        Text("系统剪贴板可能被第三方工具记录或同步。").font(.caption).foregroundStyle(.secondary)
    }

    private func reveal(_ url: URL) -> some View {
        Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: {
            Label(url.path, systemImage: "folder").lineLimit(2).truncationMode(.middle)
        }.buttonStyle(.link).help("在访达中显示")
    }
}

public struct RecordingSettingsView<AISettings: View>: View {
    @Binding private var preferences: RecordingPreferencesRecord
    private let aiSettings: AISettings
    @State private var failure = false

    public init(preferences: Binding<RecordingPreferencesRecord>, @ViewBuilder aiSettings: () -> AISettings) {
        _preferences = preferences
        self.aiSettings = aiSettings()
    }

    public var body: some View {
        Form {
            Section("录音") {
                directory(audio: true)
                Picker("文字输出", selection: $preferences.outputMode) {
                    Text("保存到文件").tag(RecordingPreferencesRecord.OutputMode.file)
                    Text("系统剪贴板").tag(RecordingPreferencesRecord.OutputMode.clipboard)
                }.pickerStyle(.menu)
                if preferences.outputMode == .file {
                    directory(audio: false)
                } else {
                    Text("系统剪贴板可能被第三方工具记录或同步。").foregroundStyle(.secondary)
                }
            }
            aiSettings
        }
        .formStyle(.grouped)
        .alert(RecordingError.directory.rawValue, isPresented: $failure) { Button("好") {} }
    }

    private func directory(audio: Bool) -> some View {
        let path = audio ? preferences.audioDirectoryDisplayPath : preferences.textDirectoryDisplayPath
        return LabeledContent(audio ? "音频目录" : "文本目录") {
            Text(path ?? RecordingDirectoryManager.defaultURL(audio: audio).path)
                .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            Button("选择…") {
                guard let url = RecordingDirectoryManager.choose() else { return }
                do {
                    let bookmark = try RecordingDirectoryManager.bookmark(url)
                    var updated = preferences
                    if audio {
                        updated.audioDirectoryBookmarkBase64 = bookmark
                        updated.audioDirectoryDisplayPath = url.path
                    } else {
                        updated.textDirectoryBookmarkBase64 = bookmark
                        updated.textDirectoryDisplayPath = url.path
                    }
                    preferences = updated
                } catch { failure = true }
            }
        }
    }
}
