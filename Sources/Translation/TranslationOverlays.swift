import AppKit
import MacPowerToysCore
import SwiftUI

private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { acceptsInput }
    var acceptsInput = false
    init(_ frame: CGRect, input: Bool) {
        super.init(
            contentRect: frame, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        acceptsInput = input
        isOpaque = false
        backgroundColor = .clear
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isRestorable = false
        animationBehavior = .none
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    }
}

private struct Toolbar: View {
    let session: TranslationSession
    var body: some View {
        HStack(spacing: 4) {
            Button(action: session.translate) {
                Image(systemName: "translate").frame(width: 28, height: 24).contentShape(Rectangle())
            }
            .accessibilityLabel("翻译")
            .help("翻译")
            Button(action: session.cancel) {
                Image(systemName: "xmark").frame(width: 28, height: 24).contentShape(Rectangle())
            }
            .accessibilityLabel("取消")
            .help("取消")
        }.buttonStyle(.borderless).frame(width: 80, height: 36).background(.regularMaterial, in: Capsule())
    }
}

private struct TranslationResult: View {
    @Bindable var session: TranslationSession
    static let size = CGSize(width: 444, height: 402)
    static let languages = ["简体中文", "英语", "日语"]
    @State private var custom = false
    @State private var editing = false
    var body: some View {
        let busy = session.phase == .translating
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker(
                    "目标语言",
                    selection: Binding(
                        get: { custom || !Self.languages.contains(session.language) ? "自填" : session.language },
                        set: { value in
                            custom = value == "自填"
                            session.language = custom ? "" : value
                            if !custom { session.retry() }
                        })
                ) {
                    ForEach(Self.languages + ["自填"], id: \.self) { Text($0).tag($0) }
                }.pickerStyle(.menu).disabled(busy)
                if custom || !Self.languages.contains(session.language) {
                    TextField("目标语言", text: $session.language).disabled(busy).onSubmit { session.retry() }
                }
                Spacer()
                Button("关闭", systemImage: "xmark", action: session.cancel).labelStyle(.iconOnly)
            }
            Divider()
            HStack {
                Text("原文").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Button(editing ? "完成编辑" : "编辑原文", systemImage: editing ? "checkmark" : "pencil") {
                    editing.toggle()
                }
                .labelStyle(.iconOnly).buttonStyle(.borderless).disabled(busy)
            }
            Group {
                if busy && session.source.isEmpty {
                    ProgressView("正在读取原文…").controlSize(.small).frame(maxWidth: .infinity)
                } else if !editing || busy {
                    ScrollView {
                        Text(session.source).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.padding(.horizontal, 5)
                } else {
                    TextEditor(text: $session.source).scrollContentBackground(.hidden).accessibilityLabel("原文")
                }
            }
            .font(.body).lineSpacing(4)
            .frame(height: 99, alignment: .topLeading)
            .padding(8)
            .background(.quaternary.opacity(0.45), in: .rect(cornerRadius: 8))
            Text("译文").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            Group {
                if busy {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(session.source.isEmpty ? "等待读取原文" : "正在翻译…").foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            if !session.output.isEmpty {
                                Text(session.output).textSelection(.enabled).font(.body).lineSpacing(4)
                            }
                            if !session.message.isEmpty { Text(session.message).foregroundStyle(.secondary) }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }.frame(maxHeight: .infinity)
            Divider()
            HStack {
                Spacer()
                Button("复制译文", action: session.copyTranslation).disabled(session.output.isEmpty)
                Button(session.output.isEmpty ? "重试" : "重新翻译", action: session.retry).disabled(busy)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .onChange(of: busy) { if busy { editing = false } }
        .padding(16).frame(width: Self.size.width, height: Self.size.height).background(
            .regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
}

final class SelectionCanvas: NSView {
    let session: TranslationSession
    let geometry: SelectionGeometry
    var start: ((SelectionCanvas) -> Void)?
    private var origin: CGPoint?
    private var initial: CGRect?
    private var handle: SelectionGeometry.Handle?
    private var draft: CGRect?
    private var pending: CGRect?
    init(_ session: TranslationSession, screen: CGRect) {
        self.session = session
        geometry = SelectionGeometry(screen: screen)
        super.init(frame: CGRect(origin: .zero, size: screen.size))
    }
    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }
    override var needsPanelToBecomeKey: Bool { true }

    func focus() {
        guard let panel = window as? NSPanel else { return }
        panel.becomesKeyOnlyIfNeeded = false
        panel.initialFirstResponder = self
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(self)
    }

    override func cancelOperation(_ sender: Any?) { session.cancel() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .crosshair)
        guard session.phase == .adjusting else { return }
        let r = local(session.rect)
        addCursorRect(r, cursor: .openHand)
        let positions: [NSCursor.FrameResizePosition] = [
            .bottomLeft, .bottom, .bottomRight, .left, .right, .topLeft, .top, .topRight,
        ]
        let w = min(5, r.width / 3)
        let h = min(5, r.height / 3)
        let xs = [r.minX - 5, r.minX + w, r.maxX - w, r.maxX + 5]
        let ys = [r.minY - 5, r.minY + h, r.maxY - h, r.maxY + 5]
        var i = 0
        for y in 0...2 {
            for x in 0...2 where x != 1 || y != 1 {
                addCursorRect(
                    CGRect(x: xs[x], y: ys[y], width: xs[x + 1] - xs[x], height: ys[y + 1] - ys[y]),
                    cursor: .frameResize(position: positions[i], directions: .all))
                i += 1
            }
        }
    }
    private func local(_ r: CGRect) -> CGRect { r.offsetBy(dx: -geometry.screen.minX, dy: -geometry.screen.minY) }
    override func draw(_ dirtyRect: NSRect) {
        if let image = session.frame { NSGraphicsContext.current?.cgContext.draw(image, in: bounds) }
        let path = NSBezierPath(rect: bounds)
        let region = draft ?? session.rect
        let r = local(region)
        if !region.isEmpty { path.appendRect(r) }
        path.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(session.frame == nil ? 0.01 : 0.38).setFill()
        path.fill()
        guard !region.isEmpty else { return }
        NSColor.controlAccentColor.setStroke()
        let border = NSBezierPath(rect: r)
        border.lineWidth = 2
        border.stroke()
        if session.phase == .adjusting {
            NSColor.white.setFill()
            for x in [r.minX, r.midX, r.maxX] {
                for y in [r.minY, r.midY, r.maxY] where x != r.midX || y != r.midY {
                    NSBezierPath(ovalIn: CGRect(x: x - 3, y: y - 3, width: 6, height: 6)).fill()
                }
            }
        }
    }
    override func mouseDown(with event: NSEvent) {
        guard let point = window?.convertPoint(toScreen: event.locationInWindow) else { return }
        switch session.phase {
        case .idle:
            guard pending == nil, let start else { return }
            start(self)
        case .adjusting:
            guard let hit = geometry.hit(point, in: session.rect) else { return }
            handle = hit
            initial = session.rect
        default: return
        }
        origin = point
        session.touch()
    }
    override func mouseDragged(with event: NSEvent) {
        guard let origin, let p = window?.convertPoint(toScreen: event.locationInWindow) else { return }
        if let initial, let handle {
            draft = geometry.adjust(initial, handle, dx: p.x - origin.x, dy: p.y - origin.y)
        } else {
            draft = geometry.selection(origin, p)
        }
        session.touch()
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        guard origin != nil else { return }
        mouseDragged(with: event)
        origin = nil
        guard let draft else {
            session.cancel()
            return
        }
        pending = draft
        finish()
    }
    func finish() {
        needsDisplay = true
        guard session.frame != nil, let pending else { return }
        self.pending = nil
        draft = nil
        session.adjust(pending)
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            cancelOperation(nil)
            return
        }
        guard session.phase == .adjusting, origin == nil,
            let r = geometry.key(event.keyCode, shift: event.modifierFlags.contains(.shift), in: session.rect)
        else { return }
        session.adjust(r)
    }
}

@MainActor public final class TranslationCoordinator: NSObject {
    private let session: TranslationSession
    private let lifecycle: LifecycleCoordinator
    private var canvases: [OverlayPanel] = []
    private var floating: OverlayPanel?
    private var global: Any?
    private var local: Any?
    private var observer: Task<Void, Never>?
    private var launch: Task<Void, Never>?
    private var watch: Task<Void, Never>?
    private var capture: Task<Void, Never>?
    private var region = false
    private var sourcePID: pid_t?
    private var mouseDownPoint: CGPoint?
    public init(lifecycle: LifecycleCoordinator, store: SettingsStore, credentials: any CredentialStoreProtocol) {
        self.lifecycle = lifecycle
        session = TranslationSession(lifecycle: lifecycle, store: store, credentials: credentials)
        super.init()
        session.unavailable = { [weak self] text in self?.hint(text) }
        session.changed = { [weak self] in self?.render() }
    }

    public func start() {
        guard observer == nil else { return }
        NotificationCenter.default.addObserver(
            self, selector: #selector(dismiss), name: NSApplication.didChangeScreenParametersNotification,
            object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(activated), name: NSWorkspace.didActivateApplicationNotification, object: nil
        )
        observer = Task { [weak self, lifecycle] in
            for await state in await lifecycle.states() {
                guard let self, !Task.isCancelled else { return }
                let active =
                    state.enabled.contains(.translation) && state.suspensionReasons.isEmpty
                    && !state.revoked.contains(.translation)
                if !active {
                    dismiss()
                    removeMonitors()
                } else {
                    installMonitors()
                }
            }
        }
    }

    public func stop() {
        observer?.cancel()
        observer = nil
        dismiss()
        removeMonitors()
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    private func removeMonitors() {
        if let global { NSEvent.removeMonitor(global) }
        if let local { NSEvent.removeMonitor(local) }
        global = nil
        mouseDownPoint = nil
        local = nil
    }

    private func installMonitors() {
        guard global == nil, local == nil else { return }
        global = NSEvent.addGlobalMonitorForEvents(matching: [
            .leftMouseUp, .leftMouseDown, .leftMouseDragged, .rightMouseDown, .otherMouseDown, .keyDown, .keyUp,
        ]) { [weak self] event in
            guard let self else { return }
            if event.type == .keyDown && event.keyCode == 53 {
                self.dismiss()
                return
            }
            if self.region { return }
            switch event.type {
            case .leftMouseDown, .rightMouseDown, .otherMouseDown:
                self.dismiss()
                self.mouseDownPoint = event.type == .leftMouseDown ? NSEvent.mouseLocation : nil
            case .leftMouseDragged:
                if self.mouseDownPoint == nil { self.mouseDownPoint = NSEvent.mouseLocation }
            case .leftMouseUp:
                guard let start = self.mouseDownPoint else { return }
                self.mouseDownPoint = nil
                let end = NSEvent.mouseLocation
                guard event.clickCount >= 2 || hypot(end.x - start.x, end.y - start.y) >= 3 else { return }
                self.probe()
            case .keyDown where self.session.phase == .textSelected:
                if !(event.modifierFlags.contains(.shift) && (123...126).contains(event.keyCode)) {
                    self.dismiss()
                }
            case .keyUp where event.modifierFlags.contains(.shift) && (123...126).contains(event.keyCode):
                self.probe()
            default: break
            }
        }
        local = NSEvent.addLocalMonitorForEvents(matching: [
            .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseDragged, .scrollWheel,
        ]) { [weak self] event in
            guard let self, self.region || self.floating != nil else { return event }
            if event.type == .keyDown && event.keyCode == 53 {
                self.dismiss()
                return nil
            }
            if event.window === self.floating || self.canvases.contains(where: { $0 === event.window }) {
                self.session.touch()
            } else if [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type) {
                self.dismiss()
            }
            return event
        }
    }

    private var showingTextResult: Bool {
        !region && (session.phase == .translating || session.phase == .result)
    }

    @objc private func activated() {
        guard !showingTextResult else { return }
        if sourcePID != nil && NSWorkspace.shared.frontmostApplication?.processIdentifier != sourcePID { dismiss() }
    }
    @objc public func dismiss() {
        launch?.cancel()
        launch = nil
        mouseDownPoint = nil
        session.cancel()
    }

    private func probe() {
        dismiss()
        launch = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(70)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            guard AXIsProcessTrusted() else { return }
            guard await session.begin(), !Task.isCancelled else { return }
            do {
                let snapshot: SelectionReader.Snapshot
                do { snapshot = try SelectionReader.probe() }
                catch SelectionReader.Failure.unavailable {
                    try await Task.sleep(for: .milliseconds(100))
                    snapshot = try SelectionReader.probe()
                }
                guard !Task.isCancelled else { return }
                sourcePID = snapshot.pid
                session.stage(snapshot)
                monitor()
            } catch {
                guard !Task.isCancelled else { return }
                session.cancel()
            }
        }
    }

    public func showRegion() {
        dismiss()
        launch = Task { [weak self] in
            guard let self, !Task.isCancelled, await session.begin(), !Task.isCancelled else { return }
            guard CGPreflightScreenCaptureAccess() else {
                session.cancel()
                _ = CGRequestScreenCaptureAccess()
                hint("请授权屏幕录制后重新按 ⌃⌥O")
                return
            }
            region = true
            sourcePID = NSWorkspace.shared.frontmostApplication?.processIdentifier
            for display in NSScreen.screens {
                guard let id = display.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32
                else { continue }
                let panel = OverlayPanel(display.frame, input: true)
                panel.level = .screenSaver
                panel.hasShadow = false
                let canvas = SelectionCanvas(session, screen: display.frame)
                canvas.start = { [weak self] view in self?.lock(view, id: id) }
                panel.contentView = canvas
                canvases.append(panel)
                panel.orderFrontRegardless()
            }
            let target = canvases.first { $0.frame.contains(NSEvent.mouseLocation) } ?? canvases.first
            guard let canvas = target?.contentView as? SelectionCanvas else {
                dismiss()
                return
            }
            canvas.focus()
            monitor()
        }
    }

    private func lock(_ canvas: SelectionCanvas, id: CGDirectDisplayID) {
        canvas.start = nil
        canvases.removeAll { panel in
            if panel === canvas.window { return false }
            panel.orderOut(nil)
            return true
        }
        canvas.focus()
        capture = Task { [weak self, weak canvas] in
            do {
                let image = try await LocalVisionOCR.capture(id)
                guard let self, let canvas, !Task.isCancelled else { return }
                guard CGPreflightScreenCaptureAccess() else {
                    dismiss()
                    return
                }
                session.freeze(image, on: canvas.geometry.screen, display: id)
                canvas.finish()
            } catch {
                guard !Task.isCancelled else { return }
                self?.dismiss()
                self?.hint("无法捕获此屏幕")
            }
        }
    }

    private func monitor() {
        watch = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                guard let self else { return }
                await session.checkConfiguration()
                guard !Task.isCancelled else { return }
                if region {
                    if !CGPreflightScreenCaptureAccess() {
                        dismiss()
                        return
                    }
                }
            }
        }
    }

    private func clearFloating() {
        watch?.cancel()
        watch = nil
        floating?.orderOut(nil)
        floating?.contentView = nil
        floating = nil
    }

    private func hint(_ text: String) {
        clearFloating()
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) else {
            return
        }
        let frame = SelectionGeometry(screen: screen.visibleFrame).panel(
            CGRect(origin: NSEvent.mouseLocation, size: .zero), size: CGSize(width: 280, height: 44))
        let panel = OverlayPanel(frame, input: false)
        panel.contentView = NSHostingView(
            rootView: Text(text).frame(width: 280, height: 44).background(.regularMaterial, in: Capsule()))
        floating = panel
        panel.orderFrontRegardless()
        watch = Task { [weak self, weak panel] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard !Task.isCancelled, let panel, self?.floating === panel else { return }
            self?.dismiss()
        }
    }

    private func closeCanvases() {
        capture?.cancel()
        capture = nil
        region = false
        for panel in canvases {
            panel.orderOut(nil)
            panel.contentView = nil
        }
        canvases.removeAll()
    }

    private func render() {
        if session.phase == .idle {
            clearFloating()
            closeCanvases()
            sourcePID = nil
            return
        }
        if region && session.phase == .translating { closeCanvases() }
        for panel in canvases {
            if let canvas = panel.contentView {
                canvas.needsDisplay = true
                panel.invalidateCursorRects(for: canvas)
            }
        }
        if session.phase == .selecting { return }
        let result = session.phase == .translating || session.phase == .result
        if result, floating?.acceptsInput == true { return }
        floating?.orderOut(nil)
        guard let display = NSScreen.screens.max(by: { area($0) < area($1) }) else {
            dismiss()
            return
        }
        let size = result ? TranslationResult.size : CGSize(width: 80, height: 36)
        let frame = SelectionGeometry(screen: display.visibleFrame).panel(session.rect, size: size)
        let panel = OverlayPanel(frame, input: result)
        if region { panel.level = .screenSaver }
        if result {
            panel.contentView = FirstMouseHostingView(rootView: TranslationResult(session: session))
        } else {
            panel.contentView = FirstMouseHostingView(rootView: Toolbar(session: session))
        }
        floating = panel
        panel.orderFrontRegardless()
    }
    private func area(_ display: NSScreen) -> CGFloat {
        let intersection = display.frame.intersection(session.rect)
        return intersection.isNull ? 0 : intersection.width * intersection.height
    }
}
