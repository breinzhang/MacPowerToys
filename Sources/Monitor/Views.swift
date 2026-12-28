import SwiftUI

struct TrendGeometry {
    let segments: [[CGPoint]]
    let topY: CGFloat?

    static func build(sample: MonitorSnapshot, key: KeyPath<SystemSample, Reading>, size: CGSize) -> TrendGeometry {
        guard size.width > 0, size.height > 0 else {
            return TrendGeometry(segments: [], topY: nil)
        }
        var segments: [[CGPoint]] = []
        var current: [CGPoint] = []
        func flush() {
            if current.count >= 2 { segments.append(current) }
            current.removeAll(keepingCapacity: true)
        }
        for point in sample.history {
            guard let n = point[keyPath: key].number,
                  key != \.memory || point.totalMemory > 0
            else {
                flush()
                continue
            }
            if point.discontinuity { flush() }
            let rawFraction = key == \.memory ? n / Double(point.totalMemory) : n / 100
            let fraction = min(max(rawFraction, 0), 1)
            let age = (sample.system.instant - point.instant).secondsValue
            current.append(CGPoint(x: size.width * (1 - age / 60), y: size.height * (1 - fraction)))
        }
        flush()
        let topY = segments.lazy.flatMap { $0 }.map(\.y).min()
        return TrendGeometry(segments: segments, topY: topY)
    }

    func strokePath() -> Path {
        var path = Path()
        for segment in segments {
            path.move(to: segment[0])
            for point in segment.dropFirst() {
                path.addLine(to: point)
            }
        }
        return path
    }

    func fillPath(bottomY: CGFloat) -> Path {
        var path = Path()
        for segment in segments {
            path.move(to: CGPoint(x: segment[0].x, y: bottomY))
            for point in segment {
                path.addLine(to: point)
            }
            path.addLine(to: CGPoint(x: segment[segment.count - 1].x, y: bottomY))
            path.closeSubpath()
        }
        return path
    }
}

private struct Trends: View {
    let model: MonitorModel

    var body: some View {
        if let sample = model.snapshot {
            VStack(alignment: .leading) {
                HStack {
                    Text("最近 60 秒")
                    Text(sample.system.timestamp, style: .time)
                    if model.stale { Text("数据已过期").foregroundStyle(.orange) }
                }.font(.caption)
                HStack(spacing: 16) {
                    chart("CPU", sample, \.cpu, .blue)
                    chart("内存", sample, \.memory, .green)
                    chart("GPU", sample, \.gpu, .orange)
                }
            }
        } else if model.active { ProgressView("正在采样") }
        else { ContentUnavailableView("监控已关闭或暂停", systemImage: "pause.circle") }
    }

    func chart(_ label: String, _ sample: MonitorSnapshot, _ key: KeyPath<SystemSample, Reading>, _ color: Color) -> some View {
        let current = sample.system[keyPath: key]
        return VStack(alignment: .leading) {
            Text(label).font(.headline)
            Text(current.display).monospacedDigit()
            Canvas { context, size in
                let geometry = TrendGeometry.build(sample: sample, key: key, size: size)
                if let topY = geometry.topY, topY < size.height {
                    let shading = GraphicsContext.Shading.linearGradient(
                        Gradient(stops: [
                            .init(color: color.opacity(0.36), location: 0),
                            .init(color: color.opacity(0.14), location: 0.65),
                            .init(color: color.opacity(0), location: 1)
                        ]),
                        startPoint: CGPoint(x: 0, y: topY),
                        endPoint: CGPoint(x: 0, y: size.height)
                    )
                    context.fill(geometry.fillPath(bottomY: size.height), with: shading)
                }
                context.stroke(
                    geometry.strokePath(),
                    with: .color(color),
                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
                )
            }.frame(height: 42).background(.quaternary.opacity(0.4)).accessibilityHidden(true)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

@MainActor
private enum ProcessIcons {
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 256
        return cache
    }()

    static func icon(_ row: ProcessRow) -> NSImage? {
        if let path = row.path, let bundle = path.range(of: ".app/", options: .caseInsensitive) {
            let app = String(path[..<bundle.upperBound].dropLast())
            if let image = cache.object(forKey: app as NSString) { return image }
            let image = NSWorkspace.shared.icon(forFile: app)
            cache.setObject(image, forKey: app as NSString)
            return image
        }
        if let icon = NSRunningApplication(processIdentifier: row.pid)?.icon { return icon }
        guard let path = row.path else { return nil }
        if let icon = cache.object(forKey: path as NSString) { return icon }
        let icon = NSWorkspace.shared.icon(forFile: path)
        cache.setObject(icon, forKey: path as NSString)
        return icon
    }
}

private struct ProcessName: View {
    let row: ProcessRow
    var body: some View {
        HStack(spacing: 7) {
            Group {
                if let icon = ProcessIcons.icon(row) {
                    Image(nsImage: icon).resizable().scaledToFit()
                } else {
                    Image(systemName: "terminal.fill").foregroundStyle(.secondary)
                }
            }.frame(width: 18, height: 18).accessibilityHidden(true)
            Text(row.name).lineLimit(1).truncationMode(.tail).help(row.name)
        }
    }
}

private struct SummaryLine<Label: View>: View {
    let cpu: String
    let memory: String
    @ViewBuilder let label: () -> Label

    var body: some View {
        HStack(spacing: 8) {
            label().frame(maxWidth: .infinity, alignment: .leading)
            Text(cpu).frame(width: 62, alignment: .trailing)
            Text(memory).frame(width: 84, alignment: .trailing)
        }.lineLimit(1).monospacedDigit()
    }
}

public struct MonitorSummaryView: View {
    let model: MonitorModel
    let openWindow: () -> Void
    @State private var sort: ProcessSort?
    public init(model: MonitorModel, openWindow: @escaping () -> Void) {
        self.model = model
        self.openWindow = openWindow
    }

    private func header(_ title: String, column: ProcessSort.Column, active: ProcessSort) -> some View {
        let selected = active.column == column
        let ascending = active.order == .forward
        return Button {
            let order: SortOrder = selected ? (ascending ? .reverse : .forward) : (column == .name ? .forward : .reverse)
            sort = ProcessSort(column: column, order: order)
        } label: {
            HStack(spacing: 3) {
                Text(title)
                if selected {
                    Image(systemName: ascending ? "chevron.up" : "chevron.down")
                        .imageScale(.small).accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 24, alignment: column == .name ? .leading : .trailing)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(selected ? (ascending ? "升序" : "降序") : "未排序")
    }

    public var body: some View {
        VStack(alignment: .leading) {
            Trends(model: model).frame(height: 120, alignment: .top)
            if model.active {
                let rows = model.stale ? [] : model.snapshot?.summary(sortedBy: sort) ?? []
                let byMemory = rows.first?.cpu.number == nil && !rows.isEmpty
                let active = sort ?? ProcessSort(column: byMemory ? .memory : .cpu)
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        header("进程名称", column: .name, active: active)
                        header("CPU", column: .cpu, active: active).frame(width: 62)
                        header("物理内存", column: .memory, active: active).frame(width: 84)
                    }
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    .frame(height: 24)
                    Divider()
                    VStack(spacing: 0) {
                        ForEach(rows) { row in
                            SummaryLine(cpu: row.cpu.number == nil ? "—" : row.cpu.display,
                                        memory: row.memory.display) { ProcessName(row: row) }
                                .frame(height: 27)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 270, maxHeight: 270, alignment: .top)
                    .overlay {
                        if rows.isEmpty {
                            Text(model.stale ? "等待有效采样" : "暂无可读进程").foregroundStyle(.secondary)
                        }
                    }
                }
                Button("查看进程", action: openWindow)
            }
        }.onAppear { model.setMenuVisible(true) }.onDisappear { model.setMenuVisible(false) }
    }
}

private struct ActivityButton: View {
    @State private var failed = false
    var body: some View {
        Button("打开活动监视器") {
            NSWorkspace.shared.openApplication(
                at: URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"),
                configuration: .init()
            ) { _, error in
                if error != nil { Task { @MainActor in failed = true } }
            }
        }.alert("无法打开活动监视器", isPresented: $failed) { Button("好") {} }
    }
}

public struct MonitorWindowView: View {
    let model: MonitorModel
    @State private var query = ""
    @State private var order = [ProcessSort(column: .name, order: .forward)]
    public init(model: MonitorModel) { self.model = model }

    private var rows: [ProcessRow] {
        guard !model.stale else { return [] }
        return (model.snapshot?.rows ?? []).filter {
            query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)
                || $0.user.localizedCaseInsensitiveContains(query) || String($0.pid).contains(query)
        }.sorted(by: (order.first ?? ProcessSort(column: .name, order: .forward)).precedes)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Trends(model: model)
            if let sample = model.snapshot {
                let total = Reading.value(Double(sample.system.totalMemory), unit: "B", source: "physicalMemory")
                Text("物理内存 \(total.display) · Mach 估算应用、内核及压缩内存。共享内存会导致进程合计与整机用量不同。")
                Text("整机 CPU 以全机为 100%，进程 CPU 以单核为 100%。整机 GPU 来自 IOAccelerator 驱动即时读数。")
                HStack {
                    Text(sample.coverage > 0
                         ? "进程 GPU 按累计时间增量估算，最高显示 100%。并行任务可能重叠，各进程占比不能相加。"
                         : "暂无可比较的 GPU 时间数据。横线表示无法估算。")
                    Spacer()
                    ActivityButton()
                }
                if !sample.enumerated { Text("未取得完整进程列表") }
                table
                if let row = model.selected { details(row) }
            }
        }
        .padding().frame(minWidth: 820, minHeight: 540)
        .searchable(text: $query, prompt: "进程名称、PID 或用户")
        .onAppear { model.setWindowVisible(true) }
        .onDisappear { model.setWindowVisible(false) }
        .sheet(item: Binding(get: { model.confirmation }, set: { if $0 == nil && model.confirmation != nil { model.cancel() } })) { prompt in
            VStack(alignment: .leading, spacing: 12) {
                Text(prompt.force ? "强制退出？" : (prompt.target.app == nil ? "退出进程？" : "退出应用？")).font(.title2)
                Text("\(prompt.target.name) · PID \(prompt.target.identity.key.pid) · \(prompt.target.user)")
                Text(prompt.target.path).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                if prompt.target.app == nil {
                    Text("仅结束所选进程，所属应用可能中断或自动重启此进程。")
                } else if prompt.force { Text("请先处理应用中可能打开的保存对话框。强制退出不会等待保存。") }
                Text("退出将中断应用任务，未保存的数据可能丢失。确认将在 30 秒后失效。")
                HStack {
                    Spacer()
                    Button("取消") { model.cancel() }.keyboardShortcut(.defaultAction)
                    Button(prompt.force ? "强制退出" : "退出", role: .destructive) {
                        Task { await model.confirm(prompt) }
                    }
                }
            }.padding(24).frame(width: 460)
        }
    }

    private func metric(_ reading: Reading) -> some View {
        Text(reading.number == nil ? "—" : reading.display)
            .monospacedDigit().help(reading.display).accessibilityLabel(reading.display)
    }

    private var table: some View {
        Table(rows, selection: Binding(get: { model.selected?.id }, set: { id in
            if id != nil || rows.contains(where: { $0.id == model.selected?.id }) { model.select(id) }
        }), sortOrder: $order) {
            TableColumn("名称", sortUsing: ProcessSort(column: .name, order: .forward)) { ProcessName(row: $0) }.width(min: 200, ideal: 300)
            TableColumn("PID", sortUsing: ProcessSort(column: .pid, order: .forward)) { Text(String($0.pid)) }.width(64)
            TableColumn("用户", sortUsing: ProcessSort(column: .user, order: .forward)) { Text($0.user) }
            TableColumn("CPU %", sortUsing: ProcessSort()) { metric($0.cpu) }
            TableColumn("物理内存", sortUsing: ProcessSort(column: .memory)) { metric($0.memory) }
            TableColumn("GPU 估算 %", sortUsing: ProcessSort(column: .gpu)) { metric($0.estimatedGPU) }
                .width(108)
        }
    }

    private func details(_ row: ProcessRow) -> some View {
        VStack(alignment: .leading) {
            HStack {
                Text("\(row.name) · PID \(row.pid) · \(row.user)").bold()
                Text(row.cpu.display)
                Text(row.memory.display)
                Spacer()
                Button("取消锁定") { model.select(nil) }
                Button(model.forceCandidate != nil ? "强制退出…" : (row.target?.app == nil ? "退出进程…" : "退出应用…")) { model.request() }
                    .disabled(!model.canRequest)
            }
            Text(row.path ?? "路径不可用").textSelection(.enabled)
            Text(model.status.isEmpty ? row.restriction ?? "已锁定进程实例" : model.status)
        }
    }
}

public struct MonitorSettingsView: View {
    let model: MonitorModel
    public init(model: MonitorModel) { self.model = model }
    public var body: some View {
        Form {
            Section("采样策略") {
                Text("菜单或监控窗口打开时每秒采样，收起时每 5 秒更新整机、进程排行和锁定目标。保留最近 60 秒，关闭或暂停时停止采样。")
            }
            Section("数据源") {
                if let sample = model.snapshot, !model.stale {
                    LabeledContent("整机 CPU · Mach", value: sample.system.cpu.display)
                    LabeledContent("内存估算 · Mach", value: sample.system.memory.display)
                    LabeledContent("整机 GPU · IOAccelerator", value: sample.system.gpu.display)
                } else { Text(model.active ? "等待有效采样" : "监控已关闭或暂停") }
                ActivityButton()
            }
        }.formStyle(.grouped)
    }
}
