import SwiftUI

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
                var path = Path()
                var connected = false
                for point in sample.history {
                    guard let n = point[keyPath: key].number else { connected = false; continue }
                    let fraction = key == \.memory ? n / Double(point.totalMemory) : n / 100
                    let age = (sample.system.instant - point.instant).secondsValue
                    let p = CGPoint(x: size.width * (1 - age / 60), y: size.height * (1 - fraction))
                    if connected && !point.discontinuity { path.addLine(to: p) } else { path.move(to: p) }
                    connected = true
                }
                context.stroke(path, with: .color(color), lineWidth: 1.5)
            }.frame(height: 42).background(.quaternary.opacity(0.4)).accessibilityHidden(true)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ProcessName: View {
    let row: ProcessRow
    var body: some View {
        HStack {
            if case .stable = row.id, let icon = NSRunningApplication(processIdentifier: row.pid)?.icon {
                Image(nsImage: icon).resizable().frame(width: 18, height: 18)
            } else { Image(systemName: "app").frame(width: 18) }
            Text(row.name).lineLimit(1)
        }
    }
}

public struct MonitorSummaryView: View {
    let model: MonitorModel
    let openWindow: () -> Void
    public init(model: MonitorModel, openWindow: @escaping () -> Void) {
        self.model = model
        self.openWindow = openWindow
    }

    public var body: some View {
        VStack(alignment: .leading) {
            Trends(model: model)
            if model.active {
                if !model.stale {
                    ForEach(model.snapshot?.topProcesses ?? []) { row in
                        HStack {
                            ProcessName(row: row)
                            Spacer()
                            Text(row.cpu.display)
                            Text(row.memory.display).frame(minWidth: 82, alignment: .trailing)
                        }.monospacedDigit()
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
    @State private var order = [ProcessSort()]
    public init(model: MonitorModel) { self.model = model }

    private var rows: [ProcessRow] {
        guard !model.stale else { return [] }
        return (model.snapshot?.rows ?? []).filter {
            query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)
                || $0.user.localizedCaseInsensitiveContains(query) || String($0.pid).contains(query)
        }.sorted(by: (order.first ?? ProcessSort()).precedes)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Trends(model: model)
            if let sample = model.snapshot {
                let total = Reading.value(Double(sample.system.totalMemory), unit: "B", source: "physicalMemory")
                Text("物理内存 \(total.display) · Mach 估算应用、内核及压缩内存。共享内存会导致进程合计与整机用量不同。")
                Text("整机 CPU 以全机为 100%，进程 CPU 以单核为 100%。整机 GPU 来自 IOAccelerator 驱动即时读数。")
                HStack {
                    Text("逐进程 GPU 可读 \(sample.coverage)/\(sample.rows.count) · \(Reading.processGPU.display)")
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
                Text(prompt.force ? "强制退出应用？" : "退出应用？").font(.title2)
                Text("\(prompt.target.name) · PID \(prompt.target.identity.key.pid) · \(prompt.target.user)")
                Text(prompt.target.path).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                if prompt.force { Text("请先处理应用中可能打开的保存对话框。强制退出不会等待保存。") }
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

    private var table: some View {
        Table(rows, selection: Binding(get: { model.selected?.id }, set: { id in
            if id != nil || rows.contains(where: { $0.id == model.selected?.id }) { model.select(id) }
        }), sortOrder: $order) {
            TableColumn("名称", sortUsing: ProcessSort(column: .name, order: .forward)) { ProcessName(row: $0) }
            TableColumn("PID", sortUsing: ProcessSort(column: .pid, order: .forward)) { Text(String($0.pid)) }.width(64)
            TableColumn("用户", sortUsing: ProcessSort(column: .user, order: .forward)) { Text($0.user) }
            TableColumn("CPU %", sortUsing: ProcessSort()) { Text($0.cpu.display) }
            TableColumn("物理内存", sortUsing: ProcessSort(column: .memory)) { Text($0.memory.display) }
            TableColumn("GPU %", sortUsing: ProcessSort(column: .gpu)) { row in
                Text("受限").help(row.gpu.display)
            }.width(58)
            TableColumn("退出权限") { Text($0.restriction ?? "可申请退出").lineLimit(1) }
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
                Button(model.forceCandidate == nil ? "退出应用…" : "强制退出…") { model.request() }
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
                Text("菜单或监控窗口打开时每秒采样，收起时每 5 秒仅读取整机和锁定目标。保留最近 60 秒，关闭或暂停时停止采样。")
            }
            Section("数据源") {
                if let sample = model.snapshot, !model.stale {
                    LabeledContent("整机 CPU · Mach", value: sample.system.cpu.display)
                    LabeledContent("内存估算 · Mach", value: sample.system.memory.display)
                    LabeledContent("整机 GPU · IOAccelerator", value: sample.system.gpu.display)
                    LabeledContent("进程 CPU 与物理内存 · libproc", value: sample.enumerated ? "已枚举" : "未完整枚举")
                } else { Text(model.active ? "等待有效采样" : "监控已关闭或暂停") }
                LabeledContent("逐进程 GPU", value: Reading.processGPU.display)
                ActivityButton()
            }
        }.formStyle(.grouped)
    }
}
