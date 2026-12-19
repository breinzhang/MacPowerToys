import SwiftUI
import MacPowerToysMonitor
import MacPowerToysCore

final class NonActivatingPanel: NSPanel {
    override var canBecomeKey: Bool { interactive }
    private let interactive: Bool
    override var canBecomeMain: Bool { false }

    init(interactive: Bool = false) {
        self.interactive = interactive
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        level = .popUpMenu
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    }

    func present(_ view: some View, under button: NSStatusBarButton, bottomCenter: Bool = false) {
        let content = view
            .fixedSize()
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { [weak self, weak button] size in
                guard let self, let button, self.isVisible else { return }
                self.resize(to: size, under: button, bottomCenter: bottomCenter)
            }
        let host = NSHostingView(rootView: content)
        host.sizingOptions = [.intrinsicContentSize]
        contentView = host
        if interactive { initialFirstResponder = host }
        resize(to: host.fittingSize, under: button, bottomCenter: bottomCenter)
        orderFrontRegardless()
    }

    private func resize(to size: NSSize, under button: NSStatusBarButton, bottomCenter: Bool) {
        guard let window = button.window, let screen = window.screen ?? NSScreen.main else { return }
        let bounds = screen.visibleFrame
        let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
        let width = min(bounds.width, size.width)
        let height = min(bounds.height, size.height)
        let center = bottomCenter ? bounds.midX : anchor.midX
        let x = max(bounds.minX, min(center - width / 2, bounds.maxX - width))
        let top = anchor.minY > bounds.midY ? min(anchor.minY, bounds.maxY) : bounds.maxY
        let y = bottomCenter ? min(bounds.minY + 32, bounds.maxY - height) : max(bounds.minY, top - height - 4)
        let target = NSRect(x: x, y: y, width: width, height: height)
        if frame != target { setFrame(target, display: true) }
    }
}

extension Int {
    var timerText: String { String(format: "%02d:%02d", self / 60, self % 60) }
}

struct MainMenuPanelView: View {
    let model: ShellModel
    let timer: () -> Void
    let processes: () -> Void
    let recording: () -> Void
    let settings: () -> Void

    var body: some View {
        let menu = model.state.menu
        VStack(spacing: 12) {
            HStack {
                AppDockIcon(side: 30).accessibilityHidden(true)
                Text("MacPowerToys").font(.headline)
                Spacer()
                if let seconds = menu.timerSeconds {
                    Button(action: timer) {
                        HStack(spacing: 4) {
                            TomatoMark()
                            Text(seconds.timerText).monospacedDigit()
                        }
                    }
                    .buttonStyle(.accessoryBarAction)
                    .buttonBorderShape(.capsule)
                    .accessibilityHint("打开番茄钟")
                    .accessibilityLabel("番茄钟，剩余\(seconds / 60)分\(seconds % 60)秒")
                }
            }
            Divider()
            if menu.monitorEnabled {
                MonitorSummaryView(model: model.monitorModel, openWindow: processes)
            } else {
                ContentUnavailableView("系统监控已关闭", systemImage: "gauge.with.dots.needle.0percent")
                    .frame(height: 132)
            }
            Divider()
            HStack {
                if menu.pomodoroEnabled { Button("番茄钟", action: timer) }
                Button("独立录音", action: recording).disabled(!model.state.enabled.contains(.recording))
                Spacer()
                Button("设置", action: settings).accessibilityHint("打开设置窗口")
                Button("退出") { NSApp.terminate(nil) }.accessibilityHint("退出 MacPowerToys")
            }
        }
        .frame(width: 364)
        .padding(16)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
        .fixedSize(horizontal: false, vertical: true)
    }
}
