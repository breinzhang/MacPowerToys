import AppKit
import Carbon
import CoreGraphics
import SwiftUI

@MainActor
final class LongImageEditorWindowController: NSWindowController, NSWindowDelegate {
    private let baseImage: CGImage
    private let scaleFactor: CGFloat
    private let logicalSize: CGSize
    private let toolbarState = AnnotationToolbarState()
    private let onCopy: (CGImage) -> Void
    private let onSave: (CGImage) -> Void
    private let onPin: (CGImage, CGFloat) -> Void
    private let onClose: () -> Void

    var canvasView: LongImageAnnotationCanvasView!
    private var scrollView: NSScrollView!
    private var zoomLabel: NSTextField!
    private var toolbarObservation: Task<Void, Never>?
    private var toolbarContainer: NSView!
    private var closed = false
    private var zoomScale: CGFloat = 1.0

    init(
        image: CGImage,
        scaleFactor: CGFloat,
        onCopy: @escaping (CGImage) -> Void,
        onSave: @escaping (CGImage) -> Void,
        onPin: @escaping (CGImage, CGFloat) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.baseImage = image
        let effectiveScale = max(1, scaleFactor)
        self.scaleFactor = effectiveScale
        self.logicalSize = CGSize(
            width: CGFloat(image.width) / effectiveScale,
            height: CGFloat(image.height) / effectiveScale
        )
        self.onCopy = onCopy
        self.onSave = onSave
        self.onPin = onPin
        self.onClose = onClose

        let screenFrame = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let windowWidth = min(max(660, logicalSize.width + 64), screenFrame.width * 0.85)
        let windowHeight = min(max(540, logicalSize.height + 150), screenFrame.height * 0.88)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: windowWidth, height: windowHeight),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "滚动截图预览与标注"
        window.minSize = NSSize(width: 560, height: 420)
        window.isReleasedWhenClosed = false
        window.center()

        super.init(window: window)
        window.delegate = self
        setupContent(in: window)
    }

    required init?(coder: NSCoder) { nil }

    func present() {
        guard let window else { return }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(canvasView)
        fitWidth()
    }

    func dismiss() {
        guard !closed else { return }
        closed = true
        toolbarObservation?.cancel()
        toolbarObservation = nil
        canvasView?.commitActiveTextIfNeeded()
        window?.orderOut(nil)
        onClose()
    }

    func windowWillClose(_ notification: Notification) {
        dismiss()
    }

    private func setupContent(in window: NSWindow) {
        let root = NSView(frame: window.contentLayoutRect)
        root.translatesAutoresizingMaskIntoConstraints = false

        // Top zoom & dimension bar.
        let topBar = NSView()
        topBar.translatesAutoresizingMaskIntoConstraints = false

        let dimLabel = NSTextField(labelWithString: "\(baseImage.width) × \(baseImage.height) px")
        dimLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        dimLabel.textColor = .secondaryLabelColor
        dimLabel.translatesAutoresizingMaskIntoConstraints = false

        let zoomOutBtn = NSButton(image: NSImage(systemSymbolName: "minus.magnifyingglass", accessibilityDescription: "缩小")!, target: self, action: #selector(zoomOut))
        zoomOutBtn.bezelStyle = .accessoryBarAction
        zoomOutBtn.translatesAutoresizingMaskIntoConstraints = false

        zoomLabel = NSTextField(labelWithString: "100%")
        zoomLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        zoomLabel.alignment = .center
        zoomLabel.translatesAutoresizingMaskIntoConstraints = false

        let zoomInBtn = NSButton(image: NSImage(systemSymbolName: "plus.magnifyingglass", accessibilityDescription: "放大")!, target: self, action: #selector(zoomIn))
        zoomInBtn.bezelStyle = .accessoryBarAction
        zoomInBtn.translatesAutoresizingMaskIntoConstraints = false

        let fitBtn = NSButton(title: "适应宽度", target: self, action: #selector(fitWidth))
        fitBtn.bezelStyle = .accessoryBarAction
        fitBtn.translatesAutoresizingMaskIntoConstraints = false

        let actualBtn = NSButton(title: "100%", target: self, action: #selector(resetZoom))
        actualBtn.bezelStyle = .accessoryBarAction
        actualBtn.translatesAutoresizingMaskIntoConstraints = false

        let topStack = NSStackView(views: [dimLabel, NSView(), zoomOutBtn, zoomLabel, zoomInBtn, fitBtn, actualBtn])
        topStack.orientation = .horizontal
        topStack.spacing = 8
        topStack.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(topStack)

        NSLayoutConstraint.activate([
            topStack.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 14),
            topStack.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -14),
            topStack.topAnchor.constraint(equalTo: topBar.topAnchor, constant: 8),
            topStack.bottomAnchor.constraint(equalTo: topBar.bottomAnchor, constant: -8),
            zoomLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])

        // Center scrollable annotation canvas.
        scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = NSColor.windowBackgroundColor
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        canvasView = LongImageAnnotationCanvasView(
            image: baseImage,
            logicalSize: logicalSize,
            toolbarState: toolbarState
        )
        canvasView.onRequestCopy = { [weak self] in self?.performCopy() }
        canvasView.onRequestSave = { [weak self] in self?.performSave() }
        canvasView.onRequestPin = { [weak self] in self?.performPin() }
        canvasView.onRequestCancel = { [weak self] in self?.dismiss() }

        let clipView = CenteringClipView()
        clipView.drawsBackground = true
        clipView.backgroundColor = NSColor.underPageBackgroundColor
        scrollView.contentView = clipView
        scrollView.documentView = canvasView

        // Bottom shared annotation toolbar.
        let actions = AnnotationToolbarActions(
            onUndo: { [weak self] in self?.canvasView.performUndo() },
            onRedo: { [weak self] in self?.canvasView.performRedo() },
            onScrollCapture: nil,
            onPin: { [weak self] in self?.performPin() },
            onCopy: { [weak self] in self?.performCopy() },
            onSave: { [weak self] in self?.performSave() },
            onCancel: { [weak self] in self?.dismiss() }
        )
        let toolbarHost = FirstMouseHostingView(rootView: AnnotationToolbarView(state: toolbarState, actions: actions))
        toolbarHost.translatesAutoresizingMaskIntoConstraints = false
        toolbarContainer = toolbarHost

        root.addSubview(topBar)
        root.addSubview(scrollView)
        root.addSubview(toolbarHost)

        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: root.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            scrollView.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: toolbarHost.topAnchor, constant: -10),

            toolbarHost.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            toolbarHost.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12)
        ])

        window.contentView = root

        toolbarObservation = Task { [weak self] in
            guard let self else { return }
            for await _ in Observations({ (
                self.toolbarState.activeTool,
                self.toolbarState.mosaicEffect,
                self.toolbarState.mosaicShape,
                self.toolbarState.color,
                self.toolbarState.strokePreset
            ) }) {
                guard !Task.isCancelled else { return }
                self.canvasView.syncToolbarStateChanged()
            }
        }
    }

    @objc private func zoomIn() {
        applyZoom(min(3.0, zoomScale * 1.25))
    }

    @objc private func zoomOut() {
        applyZoom(max(0.2, zoomScale / 1.25))
    }

    @objc private func resetZoom() {
        applyZoom(1.0)
    }

    @objc private func fitWidth() {
        let availableWidth = max(200, scrollView.contentView.bounds.width - 36)
        let ratio = min(1.0, availableWidth / max(1, logicalSize.width))
        applyZoom(max(0.2, ratio))
    }

    private func applyZoom(_ scale: CGFloat) {
        zoomScale = scale
        canvasView.zoomScale = scale
        zoomLabel.stringValue = "\(Int((scale * 100).rounded()))%"
        // Scroll to top on initial layout if needed.
        canvasView.needsDisplay = true
    }

    private func performCopy() {
        guard let rendered = canvasView.renderFinalImage() else { return }
        onCopy(rendered)
        dismiss()
    }

    private func performSave() {
        guard let rendered = canvasView.renderFinalImage() else { return }
        onSave(rendered)
        dismiss()
    }

    private func performPin() {
        guard let rendered = canvasView.renderFinalImage() else { return }
        onPin(rendered, scaleFactor)
        dismiss()
    }
}

private final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let doc = documentView else { return rect }
        if doc.frame.width < rect.width {
            rect.origin.x = (doc.frame.width - rect.width) / 2
        }
        if doc.frame.height < rect.height {
            rect.origin.y = (doc.frame.height - rect.height) / 2
        }
        return rect
    }
}

@MainActor
final class LongImageAnnotationCanvasView: NSView {
    private let baseImage: CGImage
    private let logicalSize: CGSize
    private let toolbarState: AnnotationToolbarState

    var onRequestCopy: (() -> Void)?
    var onRequestSave: (() -> Void)?
    var onRequestPin: (() -> Void)?
    var onRequestCancel: (() -> Void)?

    var zoomScale: CGFloat = 1.0 {
        didSet {
            setFrameSize(NSSize(width: ceil(logicalSize.width * zoomScale), height: ceil(logicalSize.height * zoomScale)))
            needsDisplay = true
        }
    }

    var annotationDocument = AnnotationDocument()
    private var draftAnnotation: AnnotationItem?
    private var activeTextField: InlineAnnotationTextField?
    private var activeTextOriginInImage: CGPoint?

    private enum DragMode {
        case drawing(origin: CGPoint)
        case moving(originalItem: AnnotationItem, origin: CGPoint, hasBegunUndo: Bool)
    }

    private var dragMode: DragMode?

    init(image: CGImage, logicalSize: CGSize, toolbarState: AnnotationToolbarState) {
        self.baseImage = image
        self.logicalSize = logicalSize
        self.toolbarState = toolbarState
        super.init(frame: CGRect(origin: .zero, size: logicalSize))
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func syncToolbarStateChanged() {
        if toolbarState.activeTool != .text {
            commitActiveTextIfNeeded()
        }
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    func performUndo() {
        commitActiveTextIfNeeded()
        if annotationDocument.undo() {
            syncUndoFlags()
            needsDisplay = true
        }
    }

    func performRedo() {
        commitActiveTextIfNeeded()
        if annotationDocument.redo() {
            syncUndoFlags()
            needsDisplay = true
        }
    }

    func commitActiveTextIfNeeded() {
        activeTextField?.finish(commit: true)
    }

    func renderFinalImage() -> CGImage? {
        commitActiveTextIfNeeded()
        guard !annotationDocument.items.isEmpty else { return baseImage }
        return AnnotationRenderer.renderFinalImage(
            baseImage: baseImage,
            logicalSize: logicalSize,
            items: annotationDocument.items
        ) ?? baseImage
    }

    private func syncUndoFlags() {
        toolbarState.canUndo = annotationDocument.canUndo
        toolbarState.canRedo = annotationDocument.canRedo
    }

    private func toImagePoint(_ viewPoint: CGPoint) -> CGPoint {
        let scale = max(0.01, zoomScale)
        return CGPoint(
            x: max(0, min(logicalSize.width, viewPoint.x / scale)),
            y: max(0, min(logicalSize.height, viewPoint.y / scale))
        )
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if let tool = toolbarState.activeTool {
            addCursorRect(bounds, cursor: tool == .text ? .iBeam : .crosshair)
        } else {
            addCursorRect(bounds, cursor: .arrow)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }

        context.saveGState()
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)
        context.draw(baseImage, in: bounds)
        context.restoreGState()

        context.saveGState()
        context.scaleBy(x: zoomScale, y: zoomScale)
        AnnotationRenderer.drawItems(
            annotationDocument.items,
            baseImage: baseImage,
            logicalSize: logicalSize,
            in: context,
            selectedID: annotationDocument.selectedID
        )
        if let draftAnnotation {
            AnnotationRenderer.drawItem(
                draftAnnotation,
                baseImage: baseImage,
                logicalSize: logicalSize,
                in: context
            )
        }
        context.restoreGState()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let viewPoint = convert(event.locationInWindow, from: nil)
        if activeTextField != nil {
            commitActiveTextIfNeeded()
            return
        }

        let imagePoint = toImagePoint(viewPoint)
        if let hit = annotationDocument.hitTest(imagePoint) {
            annotationDocument.selectedID = hit.id
            dragMode = .moving(originalItem: hit, origin: imagePoint, hasBegunUndo: false)
            needsDisplay = true
            return
        }

        annotationDocument.selectedID = nil
        guard let tool = toolbarState.activeTool else {
            needsDisplay = true
            return
        }

        if tool == .text {
            beginInlineText(atViewPoint: viewPoint, imagePoint: imagePoint)
            needsDisplay = true
            return
        }

        dragMode = .drawing(origin: imagePoint)
        draftAnnotation = makeDraftItem(tool: tool, origin: imagePoint, current: imagePoint, previous: nil)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let dragMode else { return }
        let viewPoint = convert(event.locationInWindow, from: nil)
        let imagePoint = toImagePoint(viewPoint)

        switch dragMode {
        case .drawing(let origin):
            guard let tool = toolbarState.activeTool else { return }
            draftAnnotation = makeDraftItem(tool: tool, origin: origin, current: imagePoint, previous: draftAnnotation)
            needsDisplay = true

        case .moving(let originalItem, let origin, let hasBegunUndo):
            if !hasBegunUndo {
                annotationDocument.beginMoveMutation()
                self.dragMode = .moving(originalItem: originalItem, origin: origin, hasBegunUndo: true)
            }
            let moved = originalItem.translated(dx: imagePoint.x - origin.x, dy: imagePoint.y - origin.y)
            annotationDocument.replaceItem(moved)
            syncUndoFlags()
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let mode = dragMode else { return }
        dragMode = nil

        switch mode {
        case .drawing:
            if let draft = draftAnnotation, isSubstantial(draft) {
                annotationDocument.append(draft)
                syncUndoFlags()
            }
            draftAnnotation = nil
            needsDisplay = true

        case .moving:
            syncUndoFlags()
            needsDisplay = true
        }
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        if event.keyCode == UInt16(kVK_Escape) {
            if activeTextField != nil {
                activeTextField?.finish(commit: false)
            } else {
                onRequestCancel?()
            }
            return
        }

        if flags == .command, let char = event.charactersIgnoringModifiers?.lowercased() {
            switch char {
            case "z":
                performUndo()
                return
            case "c":
                onRequestCopy?()
                return
            case "s":
                onRequestSave?()
                return
            case "p":
                onRequestPin?()
                return
            default:
                break
            }
        }

        if flags == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "z" {
            performRedo()
            return
        }

        if event.keyCode == UInt16(kVK_Delete) || event.keyCode == UInt16(kVK_ForwardDelete) {
            if annotationDocument.deleteSelected() {
                syncUndoFlags()
                needsDisplay = true
            }
        }
    }

    private func beginInlineText(atViewPoint viewPoint: CGPoint, imagePoint: CGPoint) {
        commitActiveTextIfNeeded()
        let fontSize = toolbarState.strokePreset.fontSize
        let color = toolbarState.color
        let field = InlineAnnotationTextField(origin: viewPoint, fontSize: fontSize * zoomScale, color: color)
        activeTextField = field
        activeTextOriginInImage = imagePoint
        field.onCommit = { [weak self] text in
            guard let self else { return }
            self.activeTextField = nil
            if let origin = self.activeTextOriginInImage {
                let item = AnnotationItem(
                    kind: .text(origin: origin, content: text, fontSize: fontSize),
                    color: color,
                    lineWidth: self.toolbarState.strokePreset.strokeWidth
                )
                self.annotationDocument.append(item)
                self.syncUndoFlags()
            }
            self.activeTextOriginInImage = nil
            self.window?.makeFirstResponder(self)
            self.needsDisplay = true
        }
        field.onCancel = { [weak self] in
            guard let self else { return }
            self.activeTextField = nil
            self.activeTextOriginInImage = nil
            self.window?.makeFirstResponder(self)
            self.needsDisplay = true
        }
        addSubview(field)
        window?.makeFirstResponder(field)
    }

    private func makeDraftItem(
        tool: AnnotationTool,
        origin: CGPoint,
        current: CGPoint,
        previous: AnnotationItem?
    ) -> AnnotationItem {
        let color = toolbarState.color
        let stroke = toolbarState.strokePreset.strokeWidth
        switch tool {
        case .rectangle:
            let rect = CGRect(
                x: min(origin.x, current.x),
                y: min(origin.y, current.y),
                width: abs(current.x - origin.x),
                height: abs(current.y - origin.y)
            )
            return AnnotationItem(kind: .rectangle(rect), color: color, lineWidth: stroke)
        case .arrow:
            return AnnotationItem(kind: .arrow(start: origin, end: current), color: color, lineWidth: stroke)
        case .brush:
            var points: [CGPoint]
            if case .brush(let existing) = previous?.kind { points = existing } else { points = [origin] }
            if let last = points.last, hypot(current.x - last.x, current.y - last.y) >= 1.5 {
                points.append(current)
            }
            return AnnotationItem(kind: .brush(points), color: color, lineWidth: stroke)
        case .mosaic:
            let effect = toolbarState.mosaicEffect
            switch toolbarState.mosaicShape {
            case .rectangle:
                let rect = CGRect(
                    x: min(origin.x, current.x),
                    y: min(origin.y, current.y),
                    width: abs(current.x - origin.x),
                    height: abs(current.y - origin.y)
                )
                return AnnotationItem(kind: .mosaicRect(rect, effect: effect), color: color, lineWidth: stroke)
            case .brush:
                var points: [CGPoint]
                if case .mosaicBrush(let existing, _) = previous?.kind { points = existing } else { points = [origin] }
                if let last = points.last, hypot(current.x - last.x, current.y - last.y) >= 2.0 {
                    points.append(current)
                }
                return AnnotationItem(
                    kind: .mosaicBrush(points, effect: effect),
                    color: color,
                    lineWidth: toolbarState.strokePreset.mosaicBrushWidth
                )
            }
        case .text:
            return AnnotationItem(kind: .text(origin: origin, content: "", fontSize: toolbarState.strokePreset.fontSize), color: color, lineWidth: stroke)
        }
    }

    private func isSubstantial(_ item: AnnotationItem) -> Bool {
        switch item.kind {
        case .rectangle(let r), .mosaicRect(let r, _):
            return r.width >= 3 || r.height >= 3
        case .arrow(let a, let b):
            return hypot(b.x - a.x, b.y - a.y) >= 4
        case .brush(let pts), .mosaicBrush(let pts, _):
            return !pts.isEmpty
        case .text(_, let content, _):
            return !content.isEmpty
        }
    }
}
