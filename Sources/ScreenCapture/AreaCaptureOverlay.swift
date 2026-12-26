import AppKit
import Carbon
import CoreGraphics
import SwiftUI

@MainActor
final class AreaCaptureOverlayController {
    private struct DisplayOverlay {
        let display: CapturedDisplay
        let panel: CaptureOverlayPanel
        let canvas: AreaCaptureCanvasView
    }

    private let startScrollingOnSelection: Bool
    private let onCopy: (CGImage) -> Void
    private let onSave: (CGImage) -> Void
    private let onPin: (CGImage, CGRect, CGFloat) -> Void
    private let onStartScrolling: (CapturedDisplay, CGRect) -> Void
    private let onCancel: () -> Void

    private var overlays: [DisplayOverlay] = []
    private var activeOverlay: DisplayOverlay?
    private var toolbarPanel: CaptureOverlayPanel?
    private let toolbarState = AnnotationToolbarState()
    private var toolbarObservation: Task<Void, Never>?

    init(
        displays: [CapturedDisplay],
        startScrollingOnSelection: Bool,
        onCopy: @escaping (CGImage) -> Void,
        onSave: @escaping (CGImage) -> Void,
        onPin: @escaping (CGImage, CGRect, CGFloat) -> Void,
        onStartScrolling: @escaping (CapturedDisplay, CGRect) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.startScrollingOnSelection = startScrollingOnSelection
        self.onCopy = onCopy
        self.onSave = onSave
        self.onPin = onPin
        self.onStartScrolling = onStartScrolling
        self.onCancel = onCancel
        setupOverlays(displays: displays)
    }

    func close() {
        toolbarObservation?.cancel()
        toolbarObservation = nil
        toolbarPanel?.orderOut(nil)
        toolbarPanel?.contentView = nil
        toolbarPanel = nil
        for overlay in overlays {
            overlay.canvas.commitActiveTextIfNeeded()
            overlay.panel.orderOut(nil)
            overlay.panel.contentView = nil
        }
        overlays.removeAll()
        activeOverlay = nil
    }

    private func setupOverlays(displays: [CapturedDisplay]) {
        for display in displays {
            let panel = CaptureOverlayPanel(frame: display.frame, acceptsKeyInput: true, level: .screenSaver)
            let canvas = AreaCaptureCanvasView(display: display, toolbarState: toolbarState)
            canvas.onLockDisplay = { [weak self] lockedCanvas in
                self?.lockToCanvas(lockedCanvas)
            }
            canvas.onSelectionChanged = { [weak self] rect in
                self?.handleSelectionChanged(rect)
            }
            canvas.onSelectionFinalized = { [weak self] rect in
                self?.handleSelectionFinalized(rect)
            }
            canvas.onRequestCopy = { [weak self] in
                self?.performCopy()
            }
            canvas.onRequestSave = { [weak self] in
                self?.performSave()
            }
            canvas.onRequestPin = { [weak self] in
                self?.performPin()
            }
            canvas.onRequestCancel = { [weak self] in
                self?.onCancel()
            }
            panel.contentView = canvas
            panel.orderFrontRegardless()
            overlays.append(DisplayOverlay(display: display, panel: panel, canvas: canvas))
        }

        let mouse = NSEvent.mouseLocation
        let initial = overlays.first(where: { $0.display.frame.contains(mouse) }) ?? overlays.first
        initial?.canvas.focus()
        if let initial {
            let localMouse = initial.canvas.convert(initial.panel.convertPoint(fromScreen: mouse), from: nil)
            initial.canvas.updateHover(at: localMouse)
        }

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
                self.activeOverlay?.canvas.syncToolbarStateChanged()
                self.repositionToolbar()
            }
        }
    }

    private func lockToCanvas(_ lockedCanvas: AreaCaptureCanvasView) {
        guard activeOverlay == nil else { return }
        guard let matched = overlays.first(where: { $0.canvas === lockedCanvas }) else { return }
        activeOverlay = matched
        for overlay in overlays where overlay.canvas !== lockedCanvas {
            overlay.panel.orderOut(nil)
            overlay.panel.contentView = nil
        }
        overlays = [matched]
        matched.canvas.focus()
    }

    private func handleSelectionChanged(_ selection: CGRect?) {
        if selection == nil {
            hideToolbar()
        } else {
            repositionToolbar()
        }
    }

    private func handleSelectionFinalized(_ selection: CGRect) {
        guard let activeOverlay else { return }
        if startScrollingOnSelection {
            let display = activeOverlay.display
            let globalAppKitRect = activeOverlay.canvas.geometry.toAppKitGlobal(selection)
            onStartScrolling(display, globalAppKitRect)
            return
        }
        showOrUpdateToolbar()
    }

    private func showOrUpdateToolbar() {
        guard let activeOverlay, activeOverlay.canvas.selection != nil else {
            hideToolbar()
            return
        }
        if toolbarPanel == nil {
            let actions = AnnotationToolbarActions(
                onUndo: { [weak self] in self?.activeOverlay?.canvas.performUndo() },
                onRedo: { [weak self] in self?.activeOverlay?.canvas.performRedo() },
                onScrollCapture: { [weak self] in self?.triggerScrollCapture() },
                onPin: { [weak self] in self?.performPin() },
                onCopy: { [weak self] in self?.performCopy() },
                onSave: { [weak self] in self?.performSave() },
                onCancel: { [weak self] in self?.onCancel() }
            )
            let view = AnnotationToolbarView(state: toolbarState, actions: actions)
            let host = FirstMouseHostingView(rootView: view)
            let size = host.fittingSize
            let panel = CaptureOverlayPanel(frame: CGRect(origin: .zero, size: size), acceptsKeyInput: false, level: .screenSaver + 1)
            panel.contentView = host
            toolbarPanel = panel
        }
        repositionToolbar()
        toolbarPanel?.orderFrontRegardless()
    }

    private func repositionToolbar() {
        guard let panel = toolbarPanel,
              let activeOverlay,
              let selection = activeOverlay.canvas.selection,
              let host = panel.contentView
        else { return }
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        let appKitSelection = activeOverlay.canvas.geometry.toAppKitGlobal(selection)
        let target = activeOverlay.canvas.geometry.floatingToolbarFrame(
            around: appKitSelection,
            size: size,
            visibleScreen: activeOverlay.display.visibleFrame
        )
        if panel.frame != target {
            panel.setFrame(target, display: true)
        }
    }

    private func hideToolbar() {
        toolbarPanel?.orderOut(nil)
    }

    private func triggerScrollCapture() {
        guard let activeOverlay, let selection = activeOverlay.canvas.selection else { return }
        activeOverlay.canvas.commitActiveTextIfNeeded()
        let globalAppKitRect = activeOverlay.canvas.geometry.toAppKitGlobal(selection)
        onStartScrolling(activeOverlay.display, globalAppKitRect)
    }

    private func performCopy() {
        guard let image = renderCurrentSelection() else { return }
        onCopy(image)
    }

    private func performSave() {
        guard let image = renderCurrentSelection() else { return }
        onSave(image)
    }

    private func performPin() {
        guard let activeOverlay,
              let selection = activeOverlay.canvas.selection,
              let image = renderCurrentSelection() else { return }
        let appKitRect = activeOverlay.canvas.geometry.toAppKitGlobal(selection)
        onPin(image, appKitRect, activeOverlay.display.scaleFactor)
    }

    private func renderCurrentSelection() -> CGImage? {
        guard let activeOverlay else { return nil }
        return activeOverlay.canvas.renderAnnotatedSelection()
    }
}

@MainActor
final class AreaCaptureCanvasView: NSView {
    let display: CapturedDisplay
    let geometry: CaptureGeometry
    let toolbarState: AnnotationToolbarState

    var onLockDisplay: ((AreaCaptureCanvasView) -> Void)?
    var onSelectionChanged: ((CGRect?) -> Void)?
    var onSelectionFinalized: ((CGRect) -> Void)?
    var onRequestCopy: (() -> Void)?
    var onRequestSave: (() -> Void)?
    var onRequestPin: (() -> Void)?
    var onRequestCancel: (() -> Void)?

    var selection: CGRect?
    var hoveredWindow: CGRect?
    var annotationDocument = AnnotationDocument()
    private var draftAnnotation: AnnotationItem?
    private var croppedBaseCache: (selection: CGRect, image: CGImage)?

    private enum DragMode {
        case creatingSelection(origin: CGPoint, initialHover: CGRect?)
        case adjustingSelection(handle: CaptureGeometry.Handle, initialRect: CGRect, origin: CGPoint)
        case drawingAnnotation(origin: CGPoint)
        case movingAnnotation(originalItem: AnnotationItem, origin: CGPoint, hasBegunUndo: Bool)
    }

    private var dragMode: DragMode?
    private var activeTextField: InlineAnnotationTextField?
    private var activeTextOriginInImage: CGPoint?

    init(display: CapturedDisplay, toolbarState: AnnotationToolbarState) {
        self.display = display
        self.geometry = CaptureGeometry(screen: display.frame)
        self.toolbarState = toolbarState
        super.init(frame: CGRect(origin: .zero, size: display.frame.size))
        let tracking = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(tracking)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var needsPanelToBecomeKey: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func focus() {
        guard let panel = window as? NSPanel else { return }
        panel.becomesKeyOnlyIfNeeded = false
        panel.initialFirstResponder = self
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(self)
    }

    func updateHover(at point: CGPoint) {
        guard selection == nil, dragMode == nil else { return }
        let next = geometry.windowAt(point, candidates: display.windows)
        if next != hoveredWindow {
            hoveredWindow = next
            needsDisplay = true
        }
    }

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

    func renderAnnotatedSelection() -> CGImage? {
        commitActiveTextIfNeeded()
        guard let selection, let base = croppedSelectionImage(for: selection) else { return nil }
        guard !annotationDocument.items.isEmpty else { return base }
        return AnnotationRenderer.renderFinalImage(
            baseImage: base,
            logicalSize: selection.size,
            items: annotationDocument.items
        ) ?? base
    }

    private func croppedSelectionImage(for rect: CGRect) -> CGImage? {
        if let cached = croppedBaseCache, cached.selection == rect {
            return cached.image
        }
        guard let pixelRect = geometry.pixelCropRect(
            for: rect,
            imageWidth: display.image.width,
            imageHeight: display.image.height
        ), let cropped = CaptureStorage.cropIndependent(display.image, to: pixelRect) else {
            return nil
        }
        croppedBaseCache = (rect, cropped)
        return cropped
    }

    private func syncUndoFlags() {
        toolbarState.canUndo = annotationDocument.canUndo
        toolbarState.canRedo = annotationDocument.canRedo
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if toolbarState.activeTool != nil, let selection {
            addCursorRect(bounds, cursor: .arrow)
            addCursorRect(selection, cursor: toolbarState.activeTool == .text ? .iBeam : .crosshair)
            return
        }
        addCursorRect(bounds, cursor: .crosshair)
        guard let selection else { return }
        addCursorRect(selection, cursor: .openHand)
        let edge: CGFloat = 6
        let positions: [(CaptureGeometry.Handle, NSCursor)] = [
            (.topLeft, .frameResize(position: .topLeft, directions: .all)),
            (.top, .frameResize(position: .top, directions: .all)),
            (.topRight, .frameResize(position: .topRight, directions: .all)),
            (.left, .frameResize(position: .left, directions: .all)),
            (.right, .frameResize(position: .right, directions: .all)),
            (.bottomLeft, .frameResize(position: .bottomLeft, directions: .all)),
            (.bottom, .frameResize(position: .bottom, directions: .all)),
            (.bottomRight, .frameResize(position: .bottomRight, directions: .all)),
        ]
        for (handle, cursor) in positions {
            addCursorRect(handleRect(for: handle, in: selection, edge: edge), cursor: cursor)
        }
    }

    private func handleRect(for handle: CaptureGeometry.Handle, in r: CGRect, edge: CGFloat) -> CGRect {
        let w = min(edge, r.width / 3)
        let h = min(edge, r.height / 3)
        switch handle {
        case .topLeft: return CGRect(x: r.minX - edge, y: r.minY - edge, width: edge + w, height: edge + h)
        case .top: return CGRect(x: r.minX + w, y: r.minY - edge, width: max(0, r.width - w * 2), height: edge + h)
        case .topRight: return CGRect(x: r.maxX - w, y: r.minY - edge, width: edge + w, height: edge + h)
        case .left: return CGRect(x: r.minX - edge, y: r.minY + h, width: edge + w, height: max(0, r.height - h * 2))
        case .right: return CGRect(x: r.maxX - w, y: r.minY + h, width: edge + w, height: max(0, r.height - h * 2))
        case .bottomLeft: return CGRect(x: r.minX - edge, y: r.maxY - h, width: edge + w, height: edge + h)
        case .bottom: return CGRect(x: r.minX + w, y: r.maxY - h, width: max(0, r.width - w * 2), height: edge + h)
        case .bottomRight: return CGRect(x: r.maxX - w, y: r.maxY - h, width: edge + w, height: edge + h)
        case .move: return r
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }

        // Draw frozen full-screen capture (unflip locally because view is flipped).
        context.saveGState()
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)
        context.draw(display.image, in: bounds)
        context.restoreGState()

        let activeRect = selection ?? hoveredWindow

        // Dim outside the active selection or hovered window.
        let maskPath = NSBezierPath(rect: bounds)
        if let activeRect, !activeRect.isEmpty {
            maskPath.appendRect(activeRect)
        }
        maskPath.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.42).setFill()
        maskPath.fill()

        guard let activeRect, !activeRect.isEmpty else { return }

        // Draw vector annotations clipped inside the locked selection.
        if let selection, (!annotationDocument.items.isEmpty || draftAnnotation != nil) {
            let baseImage = croppedSelectionImage(for: selection)
            context.saveGState()
            context.clip(to: selection)
            context.translateBy(x: selection.minX, y: selection.minY)
            AnnotationRenderer.drawItems(
                annotationDocument.items,
                baseImage: baseImage,
                logicalSize: selection.size,
                in: context,
                selectedID: annotationDocument.selectedID
            )
            if let draftAnnotation {
                AnnotationRenderer.drawItem(
                    draftAnnotation,
                    baseImage: baseImage,
                    logicalSize: selection.size,
                    in: context
                )
            }
            context.restoreGState()
        }

        // Border stroke.
        let border = NSBezierPath(rect: activeRect)
        border.lineWidth = selection != nil ? 2 : 1.5
        NSColor.controlAccentColor.setStroke()
        border.stroke()

        // 8 resize handles only when selection is locked and no annotation tool is active.
        if let selection, toolbarState.activeTool == nil {
            drawHandles(around: selection)
        }

        drawDimensionBadge(for: activeRect)
    }

    private func drawHandles(around r: CGRect) {
        let radius: CGFloat = 3.5
        for x in [r.minX, r.midX, r.maxX] {
            for y in [r.minY, r.midY, r.maxY] where x != r.midX || y != r.midY {
                let circle = NSBezierPath(ovalIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
                NSColor.white.setFill()
                circle.fill()
                NSColor.controlAccentColor.setStroke()
                circle.lineWidth = 1.2
                circle.stroke()
            }
        }
    }

    private func drawDimensionBadge(for r: CGRect) {
        let pixelW = Int((r.width * display.scaleFactor).rounded())
        let pixelH = Int((r.height * display.scaleFactor).rounded())
        let label = "\(pixelW) × \(pixelH)"
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        let textSize = (label as NSString).size(withAttributes: attrs)
        let badgeSize = CGSize(width: textSize.width + 12, height: textSize.height + 6)
        let y = r.minY - badgeSize.height - 6 >= 4 ? r.minY - badgeSize.height - 6 : r.minY + 6
        let x = max(4, min(r.minX, bounds.width - badgeSize.width - 4))
        let badgeRect = CGRect(origin: CGPoint(x: x, y: y), size: badgeSize)
        NSColor.black.withAlphaComponent(0.72).setFill()
        NSBezierPath(roundedRect: badgeRect, xRadius: 5, yRadius: 5).fill()
        (label as NSString).draw(at: CGPoint(x: badgeRect.minX + 6, y: badgeRect.minY + 3), withAttributes: attrs)
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        updateHover(at: point)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)

        if activeTextField != nil {
            commitActiveTextIfNeeded()
            return
        }

        if selection == nil {
            onLockDisplay?(self)
            dragMode = .creatingSelection(origin: point, initialHover: hoveredWindow)
            return
        }

        guard let selection else { return }

        if let tool = toolbarState.activeTool {
            guard selection.contains(point) else { return }
            let imagePoint = CGPoint(x: point.x - selection.minX, y: point.y - selection.minY)
            if let hit = annotationDocument.hitTest(imagePoint) {
                annotationDocument.selectedID = hit.id
                dragMode = .movingAnnotation(originalItem: hit, origin: imagePoint, hasBegunUndo: false)
                needsDisplay = true
                return
            }
            annotationDocument.selectedID = nil
            if tool == .text {
                beginInlineText(atCanvasPoint: point, imagePoint: imagePoint)
                needsDisplay = true
                return
            }
            dragMode = .drawingAnnotation(origin: imagePoint)
            draftAnnotation = makeDraftItem(tool: tool, origin: imagePoint, current: imagePoint, previous: nil)
            needsDisplay = true
            return
        }

        // No annotation tool active: double-click inside selection copies immediately.
        if event.clickCount == 2, selection.contains(point) {
            onRequestCopy?()
            return
        }

        if let handle = geometry.hitTest(point, in: selection) {
            dragMode = .adjustingSelection(handle: handle, initialRect: selection, origin: point)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let dragMode else { return }
        let point = convert(event.locationInWindow, from: nil)

        switch dragMode {
        case .creatingSelection(let origin, _):
            if hypot(point.x - origin.x, point.y - origin.y) >= 4 {
                hoveredWindow = nil
                selection = geometry.selection(from: origin, to: point)
                onSelectionChanged?(selection)
                needsDisplay = true
            }

        case .adjustingSelection(let handle, let initialRect, let origin):
            let updated = geometry.adjust(initialRect, handle: handle, dx: point.x - origin.x, dy: point.y - origin.y)
            if updated != selection {
                selection = updated
                croppedBaseCache = nil
                onSelectionChanged?(updated)
                needsDisplay = true
            }

        case .drawingAnnotation(let origin):
            guard let selection, let tool = toolbarState.activeTool else { return }
            let clamped = CGPoint(
                x: max(0, min(selection.width, point.x - selection.minX)),
                y: max(0, min(selection.height, point.y - selection.minY))
            )
            draftAnnotation = makeDraftItem(tool: tool, origin: origin, current: clamped, previous: draftAnnotation)
            needsDisplay = true

        case .movingAnnotation(let originalItem, let origin, let hasBegunUndo):
            guard let selection else { return }
            let imagePoint = CGPoint(x: point.x - selection.minX, y: point.y - selection.minY)
            if !hasBegunUndo {
                annotationDocument.beginMoveMutation()
                self.dragMode = .movingAnnotation(originalItem: originalItem, origin: origin, hasBegunUndo: true)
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
        case .creatingSelection(_, let initialHover):
            if selection == nil, let initialHover {
                selection = initialHover
                hoveredWindow = nil
            }
            if let selection {
                croppedBaseCache = nil
                window?.invalidateCursorRects(for: self)
                onSelectionChanged?(selection)
                onSelectionFinalized?(selection)
                needsDisplay = true
            }

        case .adjustingSelection:
            if let selection {
                window?.invalidateCursorRects(for: self)
                onSelectionFinalized?(selection)
            }

        case .drawingAnnotation:
            if let draft = draftAnnotation, isSubstantial(draft) {
                annotationDocument.append(draft)
                syncUndoFlags()
            }
            draftAnnotation = nil
            needsDisplay = true

        case .movingAnnotation:
            syncUndoFlags()
            needsDisplay = true
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        if activeTextField != nil {
            commitActiveTextIfNeeded()
            return
        }
        if selection != nil {
            selection = nil
            croppedBaseCache = nil
            annotationDocument.reset()
            draftAnnotation = nil
            toolbarState.activeTool = nil
            syncUndoFlags()
            onSelectionChanged?(nil)
            window?.invalidateCursorRects(for: self)
            let point = convert(event.locationInWindow, from: nil)
            updateHover(at: point)
            needsDisplay = true
        } else {
            onRequestCancel?()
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

        if event.keyCode == UInt16(kVK_Return) || event.keyCode == UInt16(kVK_ANSI_KeypadEnter) {
            if activeTextField != nil {
                commitActiveTextIfNeeded()
            } else if selection != nil {
                onRequestCopy?()
            }
            return
        }

        if flags == .command, let char = event.charactersIgnoringModifiers?.lowercased() {
            switch char {
            case "z":
                performUndo()
                return
            case "c":
                if selection != nil { onRequestCopy?() }
                return
            case "s":
                if selection != nil { onRequestSave?() }
                return
            case "p":
                if selection != nil { onRequestPin?() }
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
                return
            }
        }

        if toolbarState.activeTool == nil, let selection,
           let nudged = geometry.nudge(selection, keyCode: event.keyCode, shift: flags.contains(.shift)) {
            self.selection = nudged
            croppedBaseCache = nil
            onSelectionChanged?(nudged)
            needsDisplay = true
        }
    }

    private func beginInlineText(atCanvasPoint canvasPoint: CGPoint, imagePoint: CGPoint) {
        commitActiveTextIfNeeded()
        let fontSize = toolbarState.strokePreset.fontSize
        let color = toolbarState.color
        let field = InlineAnnotationTextField(origin: canvasPoint, fontSize: fontSize, color: color)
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
            if case .brush(let existing) = previous?.kind {
                points = existing
            } else {
                points = [origin]
            }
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
                if case .mosaicBrush(let existing, _) = previous?.kind {
                    points = existing
                } else {
                    points = [origin]
                }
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
