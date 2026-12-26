import AppKit
import Carbon
import CoreGraphics
import Foundation

@MainActor
public final class PinnedImagePanel: NSPanel {
    public let pinID = UUID()
    public let image: CGImage
    public let baseLogicalSize: CGSize
    public private(set) var currentScale: CGFloat = 1.0
    public private(set) var currentOpacity: CGFloat = 1.0

    var onCopy: ((CGImage) -> Void)?
    var onSave: ((CGImage) -> Void)?
    var onDelete: ((PinnedImagePanel) -> Void)?
    var onDeleteAll: (() -> Void)?
    var totalPinCount: (() -> Int)?

    private var pinView: PinnedImageContentView!
    private var hudTask: Task<Void, Never>?

    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { false }

    public init(image: CGImage, initialAppKitFrame: CGRect, scaleFactor: CGFloat) {
        self.image = image
        let effectiveScale = max(1, scaleFactor)
        self.baseLogicalSize = CGSize(
            width: max(24, CGFloat(image.width) / effectiveScale),
            height: max(24, CGFloat(image.height) / effectiveScale)
        )
        let startScale = initialAppKitFrame.width / self.baseLogicalSize.width
        self.currentScale = max(0.2, min(4.0, startScale))

        super.init(
            contentRect: initialAppKitFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isRestorable = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let view = PinnedImageContentView(frame: CGRect(origin: .zero, size: initialAppKitFrame.size), image: image)
        view.autoresizingMask = [.width, .height]
        view.onScrollZoom = { [weak self] delta in
            self?.adjustZoom(byDelta: delta)
        }
        view.onScrollOpacity = { [weak self] delta in
            self?.adjustOpacity(byDelta: delta)
        }
        view.onResetScale = { [weak self] in
            self?.setScale(1.0)
        }
        view.onCopy = { [weak self] in
            guard let self else { return }
            self.onCopy?(self.image)
        }
        view.onSave = { [weak self] in
            guard let self else { return }
            self.onSave?(self.image)
        }
        view.onDelete = { [weak self] in
            guard let self else { return }
            self.deletePin()
        }
        view.onDeleteAll = { [weak self] in
            self?.onDeleteAll?()
        }
        view.onSetOpacity = { [weak self] opacity in
            self?.setOpacity(opacity)
        }
        view.currentOpacityProvider = { [weak self] in
            self?.currentOpacity ?? 1.0
        }
        view.totalPinCountProvider = { [weak self] in
            self?.totalPinCount?() ?? 1
        }
        pinView = view
        contentView = view
    }

    public func present() {
        orderFrontRegardless()
    }

    public func setScale(_ scale: CGFloat, showHUD: Bool = true) {
        let clamped = max(0.2, min(4.0, scale))
        currentScale = clamped
        let newSize = CGSize(
            width: max(32, (baseLogicalSize.width * clamped).rounded()),
            height: max(32, (baseLogicalSize.height * clamped).rounded())
        )
        let center = CGPoint(x: frame.midX, y: frame.midY)
        let newFrame = CGRect(
            x: (center.x - newSize.width / 2).rounded(),
            y: (center.y - newSize.height / 2).rounded(),
            width: newSize.width,
            height: newSize.height
        )
        setFrame(newFrame, display: true)
        if showHUD {
            showTransientBadge("\(Int((clamped * 100).rounded()))%")
        }
    }

    public func adjustZoom(byDelta delta: CGFloat) {
        guard abs(delta) > 0.01 else { return }
        let factor = 1.0 + max(-0.18, min(0.18, delta * 0.015))
        setScale(currentScale * factor)
    }

    public func setOpacity(_ opacity: CGFloat, showHUD: Bool = true) {
        let clamped = max(0.2, min(1.0, opacity))
        currentOpacity = clamped
        alphaValue = clamped
        if showHUD {
            showTransientBadge("透明度 \(Int((clamped * 100).rounded()))%")
        }
    }

    public func adjustOpacity(byDelta delta: CGFloat) {
        guard abs(delta) > 0.01 else { return }
        let step = max(-0.12, min(0.12, delta * 0.01))
        setOpacity(currentOpacity + step)
    }

    public func deletePin() {
        hudTask?.cancel()
        hudTask = nil
        orderOut(nil)
        onDelete?(self)
    }

    public func showTransientBadge(_ text: String) {
        hudTask?.cancel()
        pinView.badgeText = text
        pinView.needsDisplay = true
        hudTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(900)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.pinView.badgeText = nil
            self.pinView.needsDisplay = true
        }
    }

    func buildContextMenu() -> NSMenu {
        pinView.buildContextMenu()
    }
}

@MainActor
final class PinnedImageContentView: NSView {
    private let image: CGImage
    var badgeText: String?
    private var isHovered = false
    private var dragStartScreenPoint: CGPoint?
    private var dragStartWindowOrigin: CGPoint?

    var onScrollZoom: ((CGFloat) -> Void)?
    var onScrollOpacity: ((CGFloat) -> Void)?
    var onResetScale: (() -> Void)?
    var onCopy: (() -> Void)?
    var onSave: (() -> Void)?
    var onDelete: (() -> Void)?
    var onDeleteAll: (() -> Void)?
    var onSetOpacity: ((CGFloat) -> Void)?
    var currentOpacityProvider: (() -> CGFloat)?
    var totalPinCountProvider: (() -> Int)?

    init(frame: CGRect, image: CGImage) {
        self.image = image
        super.init(frame: frame)
        let tracking = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(tracking)
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let cornerRadius: CGFloat = 6
        let clipPath = NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius)

        context.saveGState()
        clipPath.addClip()
        context.interpolationQuality = .high
        context.draw(image, in: bounds)
        context.restoreGState()

        let borderPath = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), xRadius: cornerRadius, yRadius: cornerRadius)
        borderPath.lineWidth = isHovered ? 2.0 : 1.0
        (isHovered ? NSColor.controlAccentColor : NSColor.black.withAlphaComponent(0.22)).setStroke()
        borderPath.stroke()

        if let badgeText {
            drawBadge(badgeText)
        }
    }

    private func drawBadge(_ text: String) {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        let size = (text as NSString).size(withAttributes: attrs)
        let pillSize = CGSize(width: size.width + 18, height: size.height + 10)
        let pillRect = CGRect(
            x: (bounds.width - pillSize.width) / 2,
            y: (bounds.height - pillSize.height) / 2,
            width: pillSize.width,
            height: pillSize.height
        )
        NSColor.black.withAlphaComponent(0.72).setFill()
        NSBezierPath(roundedRect: pillRect, xRadius: pillSize.height / 2, yRadius: pillSize.height / 2).fill()
        (text as NSString).draw(
            at: CGPoint(x: pillRect.minX + 9, y: pillRect.minY + 5),
            withAttributes: attrs
        )
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(self)
        if event.clickCount == 2 {
            onResetScale?()
            return
        }
        guard let window else { return }
        dragStartScreenPoint = NSEvent.mouseLocation
        dragStartWindowOrigin = window.frame.origin
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window, let startMouse = dragStartScreenPoint, let startOrigin = dragStartWindowOrigin else { return }
        let current = NSEvent.mouseLocation
        let nextOrigin = CGPoint(
            x: startOrigin.x + (current.x - startMouse.x),
            y: startOrigin.y + (current.y - startMouse.y)
        )
        window.setFrameOrigin(nextOrigin)
    }

    override func mouseUp(with event: NSEvent) {
        dragStartScreenPoint = nil
        dragStartWindowOrigin = nil
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.25 : event.scrollingDeltaY * 2.5
        if event.modifierFlags.contains(.option) {
            onScrollOpacity?(delta)
        } else {
            onScrollZoom?(delta)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        window?.makeKeyAndOrderFront(nil)
        let menu = buildContextMenu()
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == UInt16(kVK_Escape)
            || event.keyCode == UInt16(kVK_Delete)
            || event.keyCode == UInt16(kVK_ForwardDelete) {
            onDelete?()
            return
        }
        if flags == .command, let char = event.charactersIgnoringModifiers?.lowercased() {
            switch char {
            case "w":
                onDelete?()
                return
            case "c":
                onCopy?()
                return
            case "s":
                onSave?()
                return
            case "0":
                onResetScale?()
                return
            default:
                break
            }
        }
    }

    func buildContextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let copyItem = menu.addItem(withTitle: "复制图片", action: #selector(handleCopy), keyEquivalent: "c")
        copyItem.target = self

        let saveItem = menu.addItem(withTitle: "保存图片", action: #selector(handleSave), keyEquivalent: "s")
        saveItem.target = self

        menu.addItem(.separator())

        let resetItem = menu.addItem(withTitle: "还原 100% 尺寸", action: #selector(handleResetScale), keyEquivalent: "0")
        resetItem.target = self

        let opacityMenuItem = menu.addItem(withTitle: "透明度", action: nil, keyEquivalent: "")
        let opacitySubmenu = NSMenu()
        let currentOpacity = currentOpacityProvider?() ?? 1.0
        for percent in [100, 80, 60, 40] {
            let item = opacitySubmenu.addItem(
                withTitle: "\(percent)%",
                action: #selector(handleSelectOpacity(_:)),
                keyEquivalent: ""
            )
            item.tag = percent
            item.target = self
            if abs(currentOpacity - CGFloat(percent) / 100.0) < 0.08 {
                item.state = .on
            }
        }
        opacityMenuItem.submenu = opacitySubmenu

        menu.addItem(.separator())

        let deleteItem = menu.addItem(withTitle: "删除贴图", action: #selector(handleDelete), keyEquivalent: "")
        deleteItem.target = self

        if (totalPinCountProvider?() ?? 1) > 1 {
            let deleteAllItem = menu.addItem(withTitle: "删除全部贴图", action: #selector(handleDeleteAll), keyEquivalent: "")
            deleteAllItem.target = self
        }

        return menu
    }

    @objc private func handleCopy() { onCopy?() }
    @objc private func handleSave() { onSave?() }
    @objc private func handleResetScale() { onResetScale?() }
    @objc private func handleDelete() { onDelete?() }
    @objc private func handleDeleteAll() { onDeleteAll?() }
    @objc private func handleSelectOpacity(_ sender: NSMenuItem) {
        onSetOpacity?(CGFloat(sender.tag) / 100.0)
    }
}
