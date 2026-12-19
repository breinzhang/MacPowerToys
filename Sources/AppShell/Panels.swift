import SwiftUI
import Charts
import MacPowerToysCore

final class NonActivatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        level = .popUpMenu
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    }

    func present(_ view: some View, under button: NSStatusBarButton) {
        let content = view.padding(16)
            .glassEffect(.regular, in: .rect(cornerRadius: 20))
            .fixedSize()
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { [weak self, weak button] size in
                guard let self, let button, self.isVisible else { return }
                self.resize(to: size, under: button)
            }
        let host = NSHostingView(rootView: content)
        host.sizingOptions = [.intrinsicContentSize]
        contentView = host
        resize(to: host.fittingSize, under: button)
        orderFrontRegardless()
    }

    private func resize(to size: NSSize, under button: NSStatusBarButton) {
        guard let window = button.window, let screen = window.screen ?? NSScreen.main else { return }
        let bounds = screen.visibleFrame
        let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
        let width = min(bounds.width, size.width)
        let height = min(bounds.height, size.height)
        let x = max(bounds.minX, min(anchor.midX - width / 2, bounds.maxX - width))
        let top = anchor.minY > bounds.midY ? min(anchor.minY, bounds.maxY) : bounds.maxY
        let y = max(bounds.minY, top - height - 4)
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
                HStack {
                    ForEach(Metric.allCases, id: \.self) { metric in
                        let samples = menu.trends[metric] ?? []
                        VStack(alignment: .leading) {
                            Text(metric.rawValue).font(.headline)
                            Text(samples.last.map { String(format: "%.1f%%", $0) } ?? "暂无数据")
                                .foregroundStyle(.secondary)
                            Chart(Array(samples.suffix(60).enumerated()), id: \.offset) { sample in
                                LineMark(x: .value("秒", sample.offset), y: .value("占用率", sample.element))
                            }
                            .chartXAxis(.hidden).chartYAxis(.hidden)
                            .chartXScale(domain: 0...59).chartYScale(domain: 0...100)
                            .frame(height: 36)
                            .accessibilityLabel(metric.rawValue + " 最近 60 秒趋势")
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                Text("最近 60 秒").font(.caption).foregroundStyle(.secondary)
                Divider()
                HStack {
                    Text("CPU 占用前十").font(.headline)
                    Spacer()
                    Button("查看进程", action: processes).accessibilityHint("打开进程列表")
                }
                if menu.processes.isEmpty {
                    ContentUnavailableView("暂无进程数据", systemImage: "waveform.path.ecg")
                        .frame(height: 132)
                }
                ForEach(menu.processes) { process in
                    LabeledContent(process.name, value: String(format: "%.1f%%", process.cpu))
                        .lineLimit(1).monospacedDigit()
                }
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
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct TimerPreview: View {
    let model: ShellModel

    var body: some View {
        VStack {
            Label("番茄钟预览", systemImage: "timer").font(.headline)
            Text((model.state.remainingSeconds ?? 1500).timerText).font(.largeTitle.monospacedDigit())
            Toggle("预览计时显示", isOn: Binding(get: { model.state.remainingSeconds != nil },
                                           set: { model.preview($0) }))
        }.frame(width: 300, height: 140)
    }
}
