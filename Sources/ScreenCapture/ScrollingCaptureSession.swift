import AppKit
import Carbon
import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import MacPowerToysCore
import ScreenCaptureKit
import SwiftUI

private let syntheticScrollTag: Int64 = 0x4D505453 // "MPTS"

@MainActor
@Observable
final class ScrollingCaptureState {
    var isAutoScrolling = false
    var statusText = "点击开始自动滚动，或直接滚动滚轮"
    var isWarning = false
    var showAccessibilityGuide = false
    var previewImage: NSImage?
    var pixelWidth = 0
    var pixelHeight = 0
    var reachedLimit = false
}

@MainActor
final class ScrollingCaptureController {
    private let display: CapturedDisplay
    private let selectionAppKitRect: CGRect
    private let maxHeightPixels: Int
    private let onFinish: (CGImage, CGFloat) -> Void
    private let onCancel: () -> Void

    private let state = ScrollingCaptureState()
    private let stitcher: ScrollStitcher
    private let streamQueue = DispatchQueue(label: "com.breinzhang.MacPowerToys.scrollCapture", qos: .userInteractive)
    private var stream: SCStream?
    private var streamOutput: ScrollStreamOutputHandler?

    private var borderPanel: CaptureOverlayPanel?
    private var previewPanel: CaptureOverlayPanel?
    private var controlPanel: CaptureOverlayPanel?

    private var autoScrollTask: Task<Void, Never>?
    private var unchangedAutoScrollTicks = 0
    private var lastAutoScrollPoint: CGPoint?
    private var globalMonitors: [Any] = []
    private var localMonitors: [Any] = []
    private var isClosed = false
    private var isProcessingFrame = false

    init(
        display: CapturedDisplay,
        selectionAppKitRect: CGRect,
        maxHeightPixels: Int,
        onFinish: @escaping (CGImage, CGFloat) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.display = display
        self.selectionAppKitRect = selectionAppKitRect
        self.maxHeightPixels = maxHeightPixels
        self.onFinish = onFinish
        self.onCancel = onCancel
        self.stitcher = ScrollStitcher(maxHeightPixels: maxHeightPixels)

        // Seed initial frame immediately from the frozen capture so preview appears at once.
        let geometry = CaptureGeometry(screen: display.frame)
        let localRect = geometry.toFlippedLocal(selectionAppKitRect)
        if let pixelRect = geometry.pixelCropRect(
            for: localRect,
            imageWidth: display.image.width,
            imageHeight: display.image.height
        ), let initialCrop = CaptureStorage.cropIndependent(display.image, to: pixelRect) {
            _ = stitcher.append(frame: initialCrop)
            state.pixelWidth = stitcher.frameWidth
            state.pixelHeight = stitcher.totalHeightPixels
            if let preview = stitcher.buildPreviewImage() {
                state.previewImage = NSImage(cgImage: preview, size: NSSize(width: preview.width, height: preview.height))
            }
        }

        setupPanels()
        installEventMonitors()
        startStream()
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        stopAutoScroll()
        removeEventMonitors()
        let activeStream = stream
        stream = nil
        streamOutput = nil
        if let activeStream {
            Task { try? await activeStream.stopCapture() }
        }
        for panel in [borderPanel, previewPanel, controlPanel] {
            panel?.orderOut(nil)
            panel?.contentView = nil
        }
        borderPanel = nil
        previewPanel = nil
        controlPanel = nil
    }

    private func setupPanels() {
        let geometry = CaptureGeometry(screen: display.frame)

        // 1. Click-through highlight frame around selection (never blocks mouse/wheel events).
        let borderInset: CGFloat = 4
        let borderFrame = selectionAppKitRect.insetBy(dx: -borderInset, dy: -borderInset)
        let border = CaptureOverlayPanel(frame: borderFrame, acceptsKeyInput: false, level: .screenSaver)
        border.ignoresMouseEvents = true
        border.contentView = ScrollHighlightBorderView(frame: CGRect(origin: .zero, size: borderFrame.size), inset: borderInset)
        border.orderFrontRegardless()
        borderPanel = border

        // 2. Live preview panel beside selection.
        let previewSize = CGSize(width: 248, height: min(520, max(280, display.visibleFrame.height * 0.65)))
        let previewFrame = geometry.sidePreviewFrame(
            beside: selectionAppKitRect,
            size: previewSize,
            visibleScreen: display.visibleFrame
        )
        let preview = CaptureOverlayPanel(frame: previewFrame, acceptsKeyInput: false, level: .screenSaver + 1)
        preview.hasShadow = true
        preview.contentView = FirstMouseHostingView(
            rootView: ScrollingPreviewPanelView(
                state: state,
                onOpenAccessibility: {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                        NSWorkspace.shared.open(url)
                    }
                }
            )
        )
        preview.orderFrontRegardless()
        previewPanel = preview

        // 3. Control bar panel below/above selection.
        let controlView = ScrollingControlBarView(
            state: state,
            onToggleAutoScroll: { [weak self] in self?.toggleAutoScroll() },
            onFinish: { [weak self] in self?.finishCapture() },
            onCancel: { [weak self] in self?.cancelCapture() }
        )
        let controlHost = FirstMouseHostingView(rootView: controlView)
        let controlSize = controlHost.fittingSize
        let controlFrame = geometry.floatingToolbarFrame(
            around: selectionAppKitRect,
            size: controlSize,
            visibleScreen: display.visibleFrame
        )
        let control = CaptureOverlayPanel(frame: controlFrame, acceptsKeyInput: true, level: .screenSaver + 1)
        control.hasShadow = true
        control.contentView = controlHost
        control.orderFrontRegardless()
        controlPanel = control
    }

    private func startStream() {
        let displayID = display.displayID
        let geometry = CaptureGeometry(screen: display.frame)
        let localSourceRect = geometry.toFlippedLocal(selectionAppKitRect)

        Task { [weak self] in
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let self, !self.isClosed else { return }
                guard let scDisplay = content.displays.first(where: { $0.displayID == displayID }) else { return }
                let ownPID = getpid()
                let ownApps = content.applications.filter {
                    $0.processID == ownPID || $0.bundleIdentifier == AppIdentity.bundleIdentifier
                }
                let filter = SCContentFilter(display: scDisplay, excludingApplications: ownApps, exceptingWindows: [])
                let config = SCStreamConfiguration()
                let clampedSource = localSourceRect.intersection(CGRect(origin: .zero, size: filter.contentRect.size))
                guard !clampedSource.isNull, clampedSource.width >= 8, clampedSource.height >= 8 else { return }
                config.sourceRect = clampedSource
                config.width = max(1, Int((clampedSource.width * CGFloat(filter.pointPixelScale)).rounded()))
                config.height = max(1, Int((clampedSource.height * CGFloat(filter.pointPixelScale)).rounded()))
                config.pixelFormat = kCVPixelFormatType_32BGRA
                config.showsCursor = false
                config.minimumFrameInterval = CMTime(value: 1, timescale: 20)
                config.queueDepth = 3

                let output = ScrollStreamOutputHandler { [weak self] image in
                    Task { @MainActor [weak self] in
                        self?.handleCapturedFrame(image)
                    }
                }
                let stream = SCStream(filter: filter, configuration: config, delegate: nil)
                try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: self.streamQueue)
                try await stream.startCapture()
                guard !self.isClosed else {
                    try? await stream.stopCapture()
                    return
                }
                self.streamOutput = output
                self.stream = stream
            } catch {
                await MainActor.run { [weak self] in
                    self?.state.isWarning = true
                    self?.state.statusText = "画面采集启动失败，请检查屏幕录制权限"
                }
            }
        }
    }

    private func handleCapturedFrame(_ image: CGImage) {
        guard !isClosed, !isProcessingFrame, !state.reachedLimit else { return }
        isProcessingFrame = true
        let stitcher = self.stitcher
        Task.detached(priority: .userInitiated) { [weak self] in
            let outcome = stitcher.append(frame: image)
            let previewCG: CGImage?
            switch outcome {
            case .appended, .reachedLimit:
                previewCG = stitcher.buildPreviewImage()
            default:
                previewCG = nil
            }
            let width = stitcher.frameWidth
            let height = stitcher.totalHeightPixels
            await MainActor.run { [weak self] in
                guard let self, !self.isClosed else { return }
                self.isProcessingFrame = false
                self.applyStitchOutcome(outcome, preview: previewCG, width: width, height: height)
            }
        }
    }

    private func applyStitchOutcome(_ outcome: ScrollStitchOutcome, preview: CGImage?, width: Int, height: Int) {
        switch outcome {
        case .initialized:
            state.pixelWidth = width
            state.pixelHeight = height

        case .appended:
            unchangedAutoScrollTicks = 0
            state.pixelWidth = width
            state.pixelHeight = height
            state.isWarning = false
            state.statusText = state.isAutoScrolling ? "正在自动滚动并拼接…" : "已拼接，可继续滚动或点击完成"
            if let preview {
                state.previewImage = NSImage(cgImage: preview, size: NSSize(width: preview.width, height: preview.height))
            }

        case .unchanged:
            if state.isAutoScrolling {
                unchangedAutoScrollTicks += 1
                if unchangedAutoScrollTicks >= 20 {
                    stopAutoScroll()
                    state.isWarning = false
                    state.statusText = "已到达页面底部，请点击完成"
                }
            }

        case .overlapLost:
            if state.isAutoScrolling {
                stopAutoScroll()
            }
            state.isWarning = true
            state.statusText = "滚动过快，请向上回滚一点"

        case .reachedLimit:
            stopAutoScroll()
            state.reachedLimit = true
            state.pixelWidth = width
            state.pixelHeight = height
            state.isWarning = true
            state.statusText = "已达到 \(maxHeightPixels) 像素高度上限，请点击完成"
            if let preview {
                state.previewImage = NSImage(cgImage: preview, size: NSSize(width: preview.width, height: preview.height))
            }
        }
    }

    private func toggleAutoScroll() {
        if state.isAutoScrolling {
            stopAutoScroll()
            state.statusText = "已暂停自动滚动，可手动滚轮或继续"
            return
        }
        guard !state.reachedLimit else { return }
        guard AXIsProcessTrusted() else {
            state.showAccessibilityGuide = true
            state.isWarning = true
            state.statusText = "自动滚动需辅助功能权限，当前可直接手动滚轮"
            return
        }
        state.showAccessibilityGuide = false
        startAutoScroll()
    }

    private func startAutoScroll() {
        stopAutoScroll()
        state.isAutoScrolling = true
        state.isWarning = false
        state.statusText = "正在自动滚动并拼接…"
        unchangedAutoScrollTicks = 0

        let screens = NSScreen.screens
        let primaryHeight = screens.first(where: { $0.frame.origin == .zero })?.frame.height ?? display.frame.height
        let cgSelection = CaptureGeometry.appKitRectToCG(selectionAppKitRect, primaryScreenHeight: primaryHeight)
        let targetPoint = CGPoint(x: cgSelection.midX, y: cgSelection.midY)
        lastAutoScrollPoint = NSEvent.mouseLocation

        // Position pointer inside the scrollable region once so wheel events route to the target scroll view.
        CGWarpMouseCursorPosition(targetPoint)
        lastAutoScrollPoint = NSEvent.mouseLocation

        autoScrollTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(65)) } catch { return }
                guard let self, !self.isClosed, self.state.isAutoScrolling else { return }
                let scrollStep: Int32 = -42
                if let event = CGEvent(
                    scrollWheelEvent2Source: nil,
                    units: .pixel,
                    wheelCount: 1,
                    wheel1: scrollStep,
                    wheel2: 0,
                    wheel3: 0
                ) {
                    event.location = targetPoint
                    event.setIntegerValueField(.eventSourceUserData, value: syntheticScrollTag)
                    event.post(tap: .cghidEventTap)
                }
            }
        }
    }

    private func stopAutoScroll() {
        autoScrollTask?.cancel()
        autoScrollTask = nil
        state.isAutoScrolling = false
        unchangedAutoScrollTicks = 0
    }

    private func finishCapture() {
        stopAutoScroll()
        let stitched = stitcher.buildImage()
        let scale = display.scaleFactor
        close()
        if let stitched {
            onFinish(stitched, scale)
        } else {
            onCancel()
        }
    }

    private func cancelCapture() {
        close()
        onCancel()
    }

    private func installEventMonitors() {
        if let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard let self, !self.isClosed else { return event }
            switch event.keyCode {
            case UInt16(kVK_Escape):
                self.cancelCapture()
                return nil
            case UInt16(kVK_Return), UInt16(kVK_ANSI_KeypadEnter):
                self.finishCapture()
                return nil
            case UInt16(kVK_Space):
                self.toggleAutoScroll()
                return nil
            default:
                return event
            }
        }) {
            localMonitors.append(local)
        }

        let globalMask: NSEvent.EventTypeMask = [.keyDown, .scrollWheel, .leftMouseDown, .mouseMoved]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: globalMask, handler: { [weak self] event in
            guard let self, !self.isClosed else { return }
            if event.type == .keyDown {
                if event.keyCode == UInt16(kVK_Escape) {
                    self.cancelCapture()
                    return
                }
                if event.keyCode == UInt16(kVK_Return) || event.keyCode == UInt16(kVK_ANSI_KeypadEnter) {
                    self.finishCapture()
                    return
                }
            }
            guard self.state.isAutoScrolling else { return }
            if event.type == .scrollWheel {
                if event.cgEvent?.getIntegerValueField(.eventSourceUserData) == syntheticScrollTag {
                    return
                }
                self.stopAutoScroll()
                self.state.statusText = "检测到手动滚轮，已切换为手动模式"
                return
            }
            if event.type == .leftMouseDown {
                let mouse = NSEvent.mouseLocation
                if self.controlPanel?.frame.contains(mouse) == true || self.previewPanel?.frame.contains(mouse) == true {
                    return
                }
                self.stopAutoScroll()
                self.state.statusText = "已暂停自动滚动"
                return
            }
            if event.type == .mouseMoved, let anchor = self.lastAutoScrollPoint {
                let now = NSEvent.mouseLocation
                if hypot(now.x - anchor.x, now.y - anchor.y) > 48 {
                    self.stopAutoScroll()
                    self.state.statusText = "检测到鼠标移动，已暂停自动滚动"
                }
            }
        }) {
            globalMonitors.append(global)
        }
    }

    private func removeEventMonitors() {
        localMonitors.forEach(NSEvent.removeMonitor)
        localMonitors.removeAll()
        globalMonitors.forEach(NSEvent.removeMonitor)
        globalMonitors.removeAll()
    }
}

private final class ScrollStreamOutputHandler: NSObject, SCStreamOutput, @unchecked Sendable {
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let onFrame: @Sendable (CGImage) -> Void

    init(onFrame: @escaping @Sendable (CGImage) -> Void) {
        self.onFrame = onFrame
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let statusRaw = attachments.first?[.status] as? Int,
           let status = SCFrameStatus(rawValue: statusRaw),
           status != .complete {
            return
        }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        guard let cgImage = ciContext.createCGImage(ciImage, from: ciImage.extent) else { return }
        onFrame(cgImage)
    }
}

final class ScrollHighlightBorderView: NSView {
    private let inset: CGFloat

    init(frame: CGRect, inset: CGFloat) {
        self.inset = inset
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let strokeRect = bounds.insetBy(dx: inset / 2, dy: inset / 2)
        let path = NSBezierPath(rect: strokeRect)
        path.lineWidth = 2.5
        NSColor.controlAccentColor.setStroke()
        path.stroke()
    }
}

struct ScrollingPreviewPanelView: View {
    @Bindable var state: ScrollingCaptureState
    let onOpenAccessibility: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("长图预览")
                    .font(.headline)
                Spacer()
                Text("\(state.pixelWidth) × \(state.pixelHeight)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 6) {
                Image(systemName: state.isWarning ? "exclamationmark.triangle.fill" : (state.isAutoScrolling ? "arrow.down.circle.fill" : "scroll"))
                    .foregroundStyle(state.isWarning ? Color.orange : Color.accentColor)
                    .font(.caption)
                Text(state.statusText)
                    .font(.caption)
                    .foregroundStyle(state.isWarning ? Color.primary : Color.secondary)
                    .lineLimit(2)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background((state.isWarning ? Color.orange : Color.accentColor).opacity(0.12), in: .rect(cornerRadius: 8))

            if state.showAccessibilityGuide {
                Button("打开系统设置授予辅助功能权限") {
                    onOpenAccessibility()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(spacing: 0) {
                        if let image = state.previewImage {
                            Image(nsImage: image)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(maxWidth: .infinity)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        } else {
                            ProgressView()
                                .frame(maxWidth: .infinity, minHeight: 120)
                        }
                        Color.clear
                            .frame(height: 1)
                            .id("scrollBottomAnchor")
                    }
                }
                .onChange(of: state.pixelHeight) {
                    proxy.scrollTo("scrollBottomAnchor", anchor: .bottom)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
    }
}

struct ScrollingControlBarView: View {
    @Bindable var state: ScrollingCaptureState
    let onToggleAutoScroll: () -> Void
    let onFinish: () -> Void
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onToggleAutoScroll) {
                Label(
                    state.isAutoScrolling ? "暂停自动滚动" : "开始自动滚动",
                    systemImage: state.isAutoScrolling ? "pause.fill" : "play.fill"
                )
            }
            .buttonStyle(.bordered)
            .disabled(state.reachedLimit)
            .help("空格键切换自动滚动")

            Button(action: onFinish) {
                Label("完成", systemImage: "checkmark")
            }
            .buttonStyle(.borderedProminent)
            .help("回车键完成拼接并进入预览标注")

            Button(action: onCancel) {
                Image(systemName: "xmark")
                    .frame(width: 24, height: 22)
            }
            .buttonStyle(.borderless)
            .help("Esc 取消滚动截图")
            .accessibilityLabel("取消")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
        .fixedSize()
    }
}
