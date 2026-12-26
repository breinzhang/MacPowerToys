import AppKit
import CoreGraphics
import MacPowerToysCore
import SwiftUI

public struct ScreenCaptureSettingsView: View {
    @Binding var preferences: ScreenCapturePreferencesRecord
    @State private var directoryError: String?

    private static let scrollHeightOptions = [10_000, 20_000, 30_000, 50_000]

    public init(preferences: Binding<ScreenCapturePreferencesRecord>) {
        _preferences = preferences
    }

    public var body: some View {
        Form {
            Section("保存位置") {
                LabeledContent("默认保存目录") {
                    Text(CaptureStorage.displayPath(for: preferences))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                HStack(spacing: 8) {
                    Button("选择目录…") {
                        pickDirectory()
                    }
                    Button("在访达中显示") {
                        revealDirectory()
                    }
                    if preferences.saveDirectoryBookmarkBase64 != nil || preferences.saveDirectoryDisplayPath != nil {
                        Button("恢复默认") {
                            var updated = preferences
                            updated.saveDirectoryBookmarkBase64 = nil
                            updated.saveDirectoryDisplayPath = nil
                            preferences = updated
                            directoryError = nil
                        }
                    }
                }
                if let directoryError {
                    Label(directoryError, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .font(.caption)
                }
            }

            Section("导出与滚动截图") {
                Picker("默认保存格式", selection: $preferences.imageFormat) {
                    Text("PNG（无损）").tag(ScreenCapturePreferencesRecord.ImageFormat.png)
                    Text("JPEG").tag(ScreenCapturePreferencesRecord.ImageFormat.jpeg)
                }
                .pickerStyle(.segmented)

                if preferences.imageFormat == .jpeg {
                    LabeledContent("JPEG 质量") {
                        HStack(spacing: 10) {
                            Slider(value: $preferences.jpegQuality, in: 0.5...1.0, step: 0.05)
                                .frame(width: 180)
                            Text("\(Int((preferences.jpegQuality * 100).rounded()))%")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: 40, alignment: .trailing)
                        }
                    }
                }

                Picker("滚动截图最大高度", selection: $preferences.maxScrollHeightPixels) {
                    ForEach(Self.scrollHeightOptions, id: \.self) { height in
                        Text("\(height) 像素").tag(height)
                    }
                }
            }

            Section("系统权限") {
                permissionRow(
                    title: "屏幕录制",
                    subtitle: "用于区域截图与滚动截图画面捕获",
                    granted: CGPreflightScreenCaptureAccess(),
                    pane: "com.apple.preference.security?Privacy_ScreenCapture"
                )
                permissionRow(
                    title: "辅助功能",
                    subtitle: "仅用于自动滚动；未授权时可直接手动滚轮拼接",
                    granted: AXIsProcessTrusted(),
                    pane: "com.apple.preference.security?Privacy_Accessibility"
                )
            }
        }
        .formStyle(.grouped)
    }

    private func permissionRow(title: String, subtitle: String, granted: Bool, pane: String) -> some View {
        LabeledContent {
            HStack(spacing: 8) {
                Text(granted ? "已允许" : "未授权")
                    .foregroundStyle(granted ? Color.secondary : Color.orange)
                Link(destination: URL(string: "x-apple.systempreferences:" + pane)!) {
                    Label("打开系统设置", systemImage: "arrow.up.forward.square")
                        .labelStyle(.iconOnly)
                }
                .help("打开系统设置中的" + title)
                .accessibilityLabel("打开" + title + "设置")
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func pickDirectory() {
        guard let url = CaptureStorage.chooseDirectory() else { return }
        do {
            let bookmark = try CaptureStorage.createBookmark(for: url)
            var updated = preferences
            updated.saveDirectoryBookmarkBase64 = bookmark
            updated.saveDirectoryDisplayPath = url.path
            preferences = updated
            directoryError = nil
        } catch let error as CaptureStorageError {
            directoryError = error.rawValue
        } catch {
            directoryError = "无法访问所选目录，请重新选择。"
        }
    }

    private func revealDirectory() {
        do {
            let access = try CaptureStorage.resolveDirectory(preferences)
            NSWorkspace.shared.activateFileViewerSelecting([access.url])
            directoryError = nil
        } catch let error as CaptureStorageError {
            directoryError = error.rawValue
        } catch {
            directoryError = "保存目录不可访问。"
        }
    }
}
