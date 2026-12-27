import AppKit
import Carbon
import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import MacPowerToysCore
import ScreenCaptureKit
import SwiftUI

@MainActor
@Observable
final class ScrollingCaptureState {
    var statusText = "请在框选区域内手动向下滚动"
    var isWarning = false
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

    let state = ScrollingCaptureState()
    private let stitcher: ScrollStitcher
    private let streamQueue = DispatchQueue(label: "com.breinzhang.MacPowerToys.scrollCapture", qos: .userInteractive)
    private let stitchQueue = DispatchQueue(label: "com.breinzhang.MacPowerToys.scrollStitch", qos: .userInitiated)
    private var stream: SCStream?
    private var streamOutput: ScrollStreamOutputHandler?

    private var borderPanel: CaptureOverlayPanel?
    private var previewPanel: CaptureOverlayPanel?
    private var controlPanel: CaptureOverlayPanel?

    private var fallbackInitialImage: CGImage?
    private var globalMonitors: [Any] = []
    private var localMonitors: [Any] = []
    private var isClosed = false
    private var isProcessingFrame = false
    private var pendingFrame: CGImage?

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

        // Show an immediate visual preview from the frozen capture while SCStream starts,
        // but initialize ScrollStitcher from the first live SCStream frame so every stitched
        // frame shares identical pixel dimensions and color pipeline.
        let geometry = CaptureGeometry(screen: display.frame)
        let localRect = geometry.toFlippedLocal(selectionAppKitRect)
        if let pixelRect = geometry.pixelCropRect(
            for: localRect,
            imageWidth: display.image.width,
            imageHeight: display.image.height
        ), let initialCrop = CaptureStorage.cropIndependent(display.image, to: pixelRect) {
            fallbackInitialImage = initialCrop
            state.pixelWidth = initialCrop.width
            state.pixelHeight = initialCrop.height
            state.previewImage = NSImage(
                cgImage: initialCrop,
                size: NSSize(width: initialCrop.width, height: initialCrop.height)
            )
        }

        setupPanels()
        installEventMonitors()
        startStream()
    }

    nonisolated static func alignedStreamCaptureParameters(
        localSourceRect: CGRect,
        contentSize: CGSize,
        pointPixelScale: CGFloat
    ) -> (sourceRect: CGRect, width: Int, height: Int)? {
        let scale = max(1.0, pointPixelScale)
        let displayBounds = CGRect(origin: .zero, size: contentSize)
        let clampedPoints = localSourceRect.standardized.intersection(displayBounds)
        guard !clampedPoints.isNull, clampedPoints.width >= 8, clampedPoints.height >= 8 else {
            return nil
        }

        let maxPixelW = max(1, Int((displayBounds.width * scale).rounded()))
        let maxPixelH = max(1, Int((displayBounds.height * scale).rounded()))
        let pxMinX = max(0, min(maxPixelW - 1, Int((clampedPoints.minX * scale).rounded(.down))))
        let pxMinY = max(0, min(maxPixelH - 1, Int((clampedPoints.minY * scale).rounded(.down))))
        let pxMaxX = max(pxMinX + 1, min(maxPixelW, Int((clampedPoints.maxX * scale).rounded(.up))))
        let pxMaxY = max(pxMinY + 1, min(maxPixelH, Int((clampedPoints.maxY * scale).rounded(.up))))
        let pixelWidth = pxMaxX - pxMinX
        let pixelHeight = pxMaxY - pxMinY

        let alignedSourceRect = CGRect(
            x: CGFloat(pxMinX) / scale,
            y: CGFloat(pxMinY) / scale,
            width: CGFloat(pixelWidth) / scale,
            height: CGFloat(pixelHeight) / scale
        )
        return (alignedSourceRect, pixelWidth, pixelHeight)
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        pendingFrame = nil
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
            rootView: ScrollingPreviewPanelView(state: state)
        )
        preview.orderFrontRegardless()
        previewPanel = preview

        // 3. Control bar panel below/above selection.
        let controlView = ScrollingControlBarView(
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
        let outputColorSpace = display.image.colorSpace
            ?? CGColorSpace(name: CGColorSpace.sRGB)
            ?? CGColorSpaceCreateDeviceRGB()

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
                guard let params = Self.alignedStreamCaptureParameters(
                    localSourceRect: localSourceRect,
                    contentSize: filter.contentRect.size,
                    pointPixelScale: CGFloat(filter.pointPixelScale)
                ) else { return }

                let config = SCStreamConfiguration()
                config.sourceRect = params.sourceRect
                config.width = params.width
                config.height = params.height
                config.scalesToFit = false
                config.pixelFormat = kCVPixelFormatType_32BGRA
                config.showsCursor = false
                config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
                config.queueDepth = 3

                let output = ScrollStreamOutputHandler(colorSpace: outputColorSpace) { [weak self] image in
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
        guard !isClosed, !state.reachedLimit else { return }
        if isProcessingFrame {
            pendingFrame = image
            return
        }
        isProcessingFrame = true
        let stitcher = self.stitcher
        stitchQueue.async { [weak self] in
            let outcome = stitcher.append(frame: image)
            let previewCG: CGImage?
            switch outcome {
            case .initialized, .appended, .reachedLimit:
                previewCG = stitcher.buildPreviewImage()
            default:
                previewCG = nil
            }
            let width = stitcher.frameWidth
            let height = stitcher.totalHeightPixels
            Task { @MainActor [weak self] in
                guard let self, !self.isClosed else { return }
                self.isProcessingFrame = false
                self.applyStitchOutcome(outcome, preview: previewCG, width: width, height: height)
                if let nextFrame = self.pendingFrame {
                    self.pendingFrame = nil
                    self.handleCapturedFrame(nextFrame)
                }
            }
        }
    }

    private func applyStitchOutcome(_ outcome: ScrollStitchOutcome, preview: CGImage?, width: Int, height: Int) {
        switch outcome {
        case .initialized:
            state.pixelWidth = width
            state.pixelHeight = height
            state.isWarning = false
            state.statusText = "请在框选区域内手动向下滚动"
            if let preview {
                state.previewImage = NSImage(cgImage: preview, size: NSSize(width: preview.width, height: preview.height))
            }

        case .appended:
            state.pixelWidth = width
            state.pixelHeight = height
            state.isWarning = false
            state.statusText = "正在拼接，继续向下滚动或点击完成"
            if let preview {
                state.previewImage = NSImage(cgImage: preview, size: NSSize(width: preview.width, height: preview.height))
            }

        case .unchanged:
            if state.isWarning && !state.reachedLimit {
                state.isWarning = false
                state.statusText = "已恢复对齐，可继续向下滚动或点击完成"
            }

        case .scrolledUp:
            if !state.reachedLimit {
                state.isWarning = false
                state.statusText = "检测到向上滚动，请向下滚动继续拼接"
            }

        case .overlapLost:
            state.isWarning = true
            state.statusText = "滚动过快，请向上回滚一点"

        case .reachedLimit:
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

    func finishCapture() {
        guard !isClosed else { return }
        let fallback = fallbackInitialImage
        let scale = display.scaleFactor
        let stitcher = self.stitcher
        let stitchQueue = self.stitchQueue
        close()
        let stitched = stitchQueue.sync { stitcher.buildImage() } ?? fallback
        if let stitched {
            onFinish(stitched, scale)
        } else {
            onCancel()
        }
    }

    func cancelCapture() {
        guard !isClosed else { return }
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
            default:
                return event
            }
        }) {
            localMonitors.append(local)
        }

        if let global = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard let self, !self.isClosed else { return }
            if event.keyCode == UInt16(kVK_Escape) {
                self.cancelCapture()
                return
            }
            if event.keyCode == UInt16(kVK_Return) || event.keyCode == UInt16(kVK_ANSI_KeypadEnter) {
                self.finishCapture()
                return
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
    private let colorSpace: CGColorSpace
    private let onFrame: @Sendable (CGImage) -> Void

    init(colorSpace: CGColorSpace, onFrame: @escaping @Sendable (CGImage) -> Void) {
        self.colorSpace = colorSpace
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
        guard let cgImage = ciContext.createCGImage(
            ciImage,
            from: ciImage.extent,
            format: .BGRA8,
            colorSpace: colorSpace
        ) ?? ciContext.createCGImage(ciImage, from: ciImage.extent) else {
            return
        }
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
                Image(systemName: state.isWarning ? "exclamationmark.triangle.fill" : "scroll")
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
    let onFinish: () -> Void
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "scroll")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("手动向下滚动")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 4)

            Divider()
                .frame(height: 16)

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
