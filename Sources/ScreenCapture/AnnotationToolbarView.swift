import AppKit
import SwiftUI

@MainActor
@Observable
public final class AnnotationToolbarState {
    public var activeTool: AnnotationTool?
    public var color: AnnotationColor = .red
    public var strokePreset: AnnotationStrokePreset = .medium
    public var mosaicEffect: MosaicEffect = .pixelate
    public var mosaicShape: MosaicShape = .brush
    public var canUndo = false
    public var canRedo = false

    public init() {}

    public func toggleTool(_ tool: AnnotationTool) {
        activeTool = activeTool == tool ? nil : tool
    }
}

public struct AnnotationToolbarActions {
    public let onUndo: () -> Void
    public let onRedo: () -> Void
    public let onScrollCapture: (() -> Void)?
    public let onPin: (() -> Void)?
    public let onCopy: () -> Void
    public let onSave: () -> Void
    public let onCancel: () -> Void

    public init(
        onUndo: @escaping () -> Void,
        onRedo: @escaping () -> Void,
        onScrollCapture: (() -> Void)? = nil,
        onPin: (() -> Void)? = nil,
        onCopy: @escaping () -> Void,
        onSave: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.onUndo = onUndo
        self.onRedo = onRedo
        self.onScrollCapture = onScrollCapture
        self.onPin = onPin
        self.onCopy = onCopy
        self.onSave = onSave
        self.onCancel = onCancel
    }
}

public struct AnnotationToolbarView: View {
    @Bindable var state: AnnotationToolbarState
    let actions: AnnotationToolbarActions

    public init(state: AnnotationToolbarState, actions: AnnotationToolbarActions) {
        self.state = state
        self.actions = actions
    }

    public var body: some View {
        VStack(spacing: 6) {
            primaryRow
            if let tool = state.activeTool {
                secondaryRow(for: tool)
            }
        }
        .fixedSize()
    }

    private var primaryRow: some View {
        HStack(spacing: 4) {
            toolButton(.rectangle, icon: "rectangle", label: "矩形")
            toolButton(.arrow, icon: "arrow.up.right", label: "箭头")
            toolButton(.brush, icon: "scribble", label: "画笔")
            toolButton(.mosaic, icon: "checkerboard.rectangle", label: "马赛克")
            textToolButton()

            divider

            actionButton(icon: "arrow.uturn.backward", label: "撤销", disabled: !state.canUndo, action: actions.onUndo)
            actionButton(icon: "arrow.uturn.forward", label: "重做", disabled: !state.canRedo, action: actions.onRedo)

            divider

            if let onScrollCapture = actions.onScrollCapture {
                actionButton(icon: "scroll", label: "滚动截图", action: onScrollCapture)
            }

            if let onPin = actions.onPin {
                actionButton(icon: "pin", label: "贴图到屏幕", action: onPin)
            }

            actionButton(icon: "square.and.arrow.down", label: "保存", action: actions.onSave)
            actionButton(icon: "doc.on.doc", label: "复制", prominent: true, action: actions.onCopy)
            actionButton(icon: "xmark", label: "取消", action: actions.onCancel)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
    }

    @ViewBuilder
    private func secondaryRow(for tool: AnnotationTool) -> some View {
        HStack(spacing: 10) {
            if tool == .mosaic {
                Picker("效果", selection: $state.mosaicEffect) {
                    ForEach(MosaicEffect.allCases, id: \.self) { effect in
                        Text(effect.title).tag(effect)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 96)

                Picker("形态", selection: $state.mosaicShape) {
                    ForEach(MosaicShape.allCases, id: \.self) { shape in
                        Text(shape.title).tag(shape)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 96)

                if state.mosaicShape == .brush {
                    divider
                    strokeDots
                }
            } else {
                strokeDots
                divider
                colorSwatches
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(0.14), radius: 6, y: 2)
    }

    private var strokeDots: some View {
        HStack(spacing: 6) {
            ForEach(AnnotationStrokePreset.allCases, id: \.self) { preset in
                let selected = state.strokePreset == preset
                let diameter: CGFloat = switch preset {
                case .thin: 6
                case .medium: 9
                case .thick: 13
                }
                Button {
                    state.strokePreset = preset
                } label: {
                    Circle()
                        .fill(selected ? Color.accentColor : Color.primary.opacity(0.65))
                        .frame(width: diameter, height: diameter)
                        .frame(width: 22, height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 5)
                                .fill(selected ? Color.accentColor.opacity(0.18) : .clear)
                        )
                }
                .buttonStyle(.plain)
                .help(preset == .thin ? "细" : preset == .medium ? "中" : "粗")
                .accessibilityLabel(preset == .thin ? "细线条" : preset == .medium ? "中等线条" : "粗线条")
            }
        }
    }

    private var colorSwatches: some View {
        HStack(spacing: 6) {
            ForEach(AnnotationColor.presets, id: \.self) { swatch in
                let selected = state.color == swatch
                Button {
                    state.color = swatch
                } label: {
                    Circle()
                        .fill(Color(nsColor: swatch.nsColor))
                        .frame(width: 15, height: 15)
                        .overlay(
                            Circle()
                                .strokeBorder(Color.primary.opacity(0.28), lineWidth: 1)
                        )
                        .padding(2)
                        .overlay(
                            Circle()
                                .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 1.8)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("标注颜色")
            }
        }
    }

    private var divider: some View {
        Divider()
            .frame(height: 18)
            .padding(.horizontal, 2)
    }

    private func toolButton(_ tool: AnnotationTool, icon: String, label: String) -> some View {
        let selected = state.activeTool == tool
        return Button {
            state.toggleTool(tool)
        } label: {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(selected ? Color.accentColor : Color.primary)
                .frame(width: 28, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill(selected ? Color.accentColor.opacity(0.18) : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }

    private func textToolButton() -> some View {
        let selected = state.activeTool == .text
        return Button {
            state.toggleTool(.text)
        } label: {
            Text("T")
                .font(.system(size: 14, weight: .bold, design: .serif))
                .foregroundStyle(selected ? Color.accentColor : Color.primary)
                .frame(width: 28, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill(selected ? Color.accentColor.opacity(0.18) : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("文字")
        .accessibilityLabel("文字")
    }

    private func actionButton(
        icon: String,
        label: String,
        disabled: Bool = false,
        prominent: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(prominent ? Color.white : (disabled ? Color.secondary.opacity(0.45) : Color.primary))
                .frame(width: 28, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill(prominent ? Color.accentColor : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(label)
        .accessibilityLabel(label)
    }
}

final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class CaptureOverlayPanel: NSPanel {
    var acceptsKeyInput: Bool
    override var canBecomeKey: Bool { acceptsKeyInput }
    override var canBecomeMain: Bool { false }

    init(frame: CGRect, acceptsKeyInput: Bool, level: NSWindow.Level = .screenSaver) {
        self.acceptsKeyInput = acceptsKeyInput
        super.init(
            contentRect: frame,
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isRestorable = false
        animationBehavior = .none
        self.level = level
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    }
}

@MainActor
final class InlineAnnotationTextField: NSTextField, NSTextFieldDelegate {
    var onCommit: ((String) -> Void)?
    var onCancel: (() -> Void)?
    private var finished = false

    init(origin: CGPoint, fontSize: CGFloat, color: AnnotationColor) {
        let minWidth: CGFloat = 120
        let height = ceil(fontSize * 1.45) + 8
        super.init(frame: CGRect(x: origin.x, y: origin.y - 2, width: minWidth, height: height))
        isBordered = false
        drawsBackground = true
        backgroundColor = NSColor.black.withAlphaComponent(0.28)
        focusRingType = .none
        font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        textColor = color.nsColor
        wantsLayer = true
        layer?.cornerRadius = 4
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.controlAccentColor.cgColor
        delegate = self
    }

    required init?(coder: NSCoder) { nil }

    func controlTextDidChange(_ obj: Notification) {
        let content = stringValue.isEmpty ? " " : stringValue
        let fontSize = font?.pointSize ?? 20
        let measured = AnnotationItem.measureText(content, fontSize: fontSize)
        var next = frame
        next.size.width = max(120, measured.width + 24)
        next.size.height = max(ceil(fontSize * 1.45) + 8, measured.height + 10)
        frame = next
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            finish(commit: true)
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            finish(commit: false)
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        finish(commit: true)
    }

    func finish(commit: Bool) {
        guard !finished else { return }
        finished = true
        let text = stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        removeFromSuperview()
        if commit && !text.isEmpty {
            onCommit?(text)
        } else {
            onCancel?()
        }
    }
}
