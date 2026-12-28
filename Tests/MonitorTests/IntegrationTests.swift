import AppKit
import MacPowerToysCore
@testable import MacPowerToysMonitor
import Testing

@Test func calibration() throws {
    let child = Process()
    child.executableURL = URL(fileURLWithPath: "/bin/zsh")
    child.arguments = ["-f", "-c", "typeset -F SECONDS=0; while (( SECONDS < 1.5 )); do :; done"]
    try child.run()
    let start = try #require(Usage.read(child.processIdentifier))
    Thread.sleep(forTimeInterval: 1)
    let end = try #require(Usage.read(child.processIdentifier))
    child.waitUntilExit()
    #expect(child.terminationStatus == 0)
    let percent = try #require(end.cpu(after: start).number)
    print("CPU=\(percent)% timebase=\(Usage.timebase.numer)/\(Usage.timebase.denom)")
    #expect((80...115).contains(percent))
    let before = try #require(Usage.read(getpid()))
    let count = 64 * 1048576
    let buffer = UnsafeMutableRawPointer.allocate(byteCount: count, alignment: 16384)
    defer { buffer.deallocate() }
    memset(buffer, 123, count)
    let after = try #require(Usage.read(getpid()))
    let change = (Double(after.bytes) - Double(before.bytes)) / 1048576
    print("MiB=\(change)")
    #expect((54...74).contains(change))
}

@Test func liveSamples() async throws {
    let sampler = MonitorSampler()
    let lifecycle = LifecycleCoordinator()
    await lifecycle.markVerifiedActive()
    let token = try #require(await lifecycle.beginOperation(module: .monitor, configRevision: 0))
    let first = try #require(await sampler.sample(expanded: true, selected: nil, lifecycle: lifecycle, token: token))
    #expect(first.topProcesses.count == 10 && first.topProcesses.allSatisfy { $0.cpu.number == nil })
    try await Task.sleep(for: .seconds(1))
    let sample = try #require(await sampler.sample(expanded: true, selected: nil, lifecycle: lifecycle, token: token))
    if let gpu = sample.system.gpu.number {
        print("GPU=\(gpu)% rows=\(sample.rows.count)")
        #expect((0...100).contains(gpu))
    } else {
        #expect(ProcessInfo.processInfo.environment["CI"] != nil)
    }
    #expect(sample.system.cpu.number != nil && sample.system.memory.number != nil)
    #expect(first.coverage == 0)
    let estimates = sample.rows.compactMap { $0.estimatedGPU.number }
    print("GPU estimates=\(estimates.count), peak=\(estimates.max() ?? 0)%")
    if !ProcessGPUCounters.read().isEmpty { #expect(!estimates.isEmpty) }
    #expect(estimates.allSatisfy { (0...100).contains($0) })
    if let measured = sample.rows.first(where: { $0.estimatedGPU.number != nil }) {
        let missing = try #require(first.rows.first)
        for order in [SortOrder.forward, .reverse] {
            #expect(ProcessSort(column: .gpu, order: order).precedes(measured, missing))
        }
    }
    #expect(sample.rows.allSatisfy { $0.user != "未知" && !$0.name.isEmpty })
    if Identity.read(1) == nil, let system = Identity.summary(1) {
        let launchd = try #require(sample.rows.first { $0.pid == 1 })
        #expect(launchd.name == system.name && launchd.user == accountName(system.uid))
        #expect(launchd.target == nil)
    }
    #expect(!sample.topProcesses.isEmpty && sample.topProcesses.count <= 10)
    for column in [ProcessSort.Column.name, .cpu, .memory] {
        for order in [SortOrder.forward, .reverse] {
            let sort = ProcessSort(column: column, order: order)
            let summary = sample.summary(sortedBy: sort)
            #expect(summary.count == 10)
            #expect(summary.map(\.id) == sample.rows.sorted(by: sort.precedes).prefix(10).map(\.id))
        }
    }
    let unknown = try #require(first.rows.first)
    let known = try #require(sample.topProcesses.first)
    for order in [SortOrder.forward, .reverse] {
        #expect(ProcessSort(column: .cpu, order: order).precedes(known, unknown))
    }
    let key = try #require(Identity.read(getpid())).key
    let collapsed = try #require(await sampler.sample(expanded: false, selected: key, lifecycle: lifecycle, token: token))
    #expect(collapsed.rows.map(\.id) == [.stable(key)])
    #expect((2...3).contains(collapsed.history.count))
    #expect(collapsed.history.last?.instant == collapsed.system.instant)
}

@Test func protectedProcesses() throws {
    let pids = try #require(Identity.allPIDs())
    var checked = Set<pid_t>()
    for pid in pids {
        let identity = Identity.read(pid)
        if Identity.path(pid) == "/System/Applications/Notes.app/Contents/MacOS/Notes",
           identity?.key.uid == getuid(), NSRunningApplication(processIdentifier: pid)?.isFinishedLaunching == true {
            #expect(try ProcessTerminationPolicy.inspect(pid).app?.processIdentifier == pid)
        }
        if pid == 1 || pid == getpid() || ["Finder", "Dock"].contains(identity?.name ?? "")
            || Identity.path(pid)?.hasPrefix("/System/Library/") == true {
            #expect((try? ProcessTerminationPolicy.inspect(pid)) == nil)
            checked.insert(pid)
        }
    }
    #expect(checked.contains(1) && checked.contains(getpid()) && checked.count > 2)
}

@MainActor
private func disposableApp(id: String, url: URL) async throws -> NSRunningApplication {
    let mac = url.appendingPathComponent("Contents/MacOS")
    try FileManager.default.createDirectory(at: mac, withIntermediateDirectories: true)
    let plist = ["CFBundleIdentifier": id, "CFBundleExecutable": "MonitorProbe",
                 "CFBundleName": "MonitorProbe", "CFBundlePackageType": "APPL", "CFBundleVersion": "1"]
    try PropertyListEncoder().encode(plist).write(to: url.appendingPathComponent("Contents/Info.plist"))
    let compiler = Process()
    compiler.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    compiler.arguments = ["swiftc", "-", "-o", mac.appendingPathComponent("MonitorProbe").path]
    let input = Pipe()
    compiler.standardInput = input
    try compiler.run()
    input.fileHandleForWriting.write(Data("""
    import AppKit
    class Delegate: NSObject, NSApplicationDelegate {
        func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
            CommandLine.arguments.contains("--allow") ? .terminateNow : .terminateCancel
        }
    }
    let delegate = Delegate()
    let app = NSApplication.shared
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    DispatchQueue.main.asyncAfter(deadline: .now() + 65) { exit(0) }
    app.run()
    """.utf8))
    try input.fileHandleForWriting.close()
    compiler.waitUntilExit()
    try #require(compiler.terminationStatus == 0)
    let config = NSWorkspace.OpenConfiguration()
    config.activates = false
    config.createsNewApplicationInstance = true
    let app = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
    try #require(app.bundleIdentifier == id && app.bundleURL?.standardizedFileURL.path == url.standardizedFileURL.path)
    return app
}

@Test @MainActor func disposableConfirmation() async throws {
    let id = "local.monitor.test." + UUID().uuidString
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent(".build/\(id).app")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    defer {
        do { try FileManager.default.removeItem(at: url) }
        catch { Issue.record("清理测试应用失败 \(error)") }
    }
    let app = try await disposableApp(id: id, url: url)
    let lifecycle = LifecycleCoordinator()
    let model = MonitorModel(lifecycle: lifecycle)
    model.setWindowVisible(true)
    await lifecycle.markVerifiedActive()
    let key = try #require(Identity.read(app.processIdentifier)).key
    let mismatch = ProcessKey(pid: key.pid, startSec: key.startSec + 1, startUsec: key.startUsec, uid: key.uid)
    #expect((try? ProcessTerminationPolicy.evaluate(mismatch)) == nil)
    func choose() async throws {
        for _ in 0..<60 {
            model.select(.stable(key))
            if model.canRequest, model.selected?.target?.app == app { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        Issue.record("无法选中测试应用 \(model.selected?.restriction ?? model.status)")
    }
    try await choose()
    model.request()
    let cancelled = try #require(model.confirmation)
    model.cancel()
    await model.confirm(cancelled)
    #expect(!app.isTerminated)
    model.request()
    let interrupted = try #require(model.confirmation)
    await lifecycle.enterSuspension(.sleep)
    await model.confirm(interrupted)
    #expect(!app.isTerminated && model.observing == nil)
    await lifecycle.leaveSuspension(.sleep)
    await lifecycle.markVerifiedActive()
    try await choose()
    model.request()
    let expired = try #require(model.confirmation)
    try await Task.sleep(for: .seconds(31))
    await model.confirm(expired)
    #expect(model.confirmation == nil && model.observing == nil && !app.isTerminated)
    model.request()
    let normal = try #require(model.confirmation)
    try #require(!normal.force && normal.target.app == app)
    await model.confirm(normal)
    #expect(model.forceCandidate == nil)
    try await Task.sleep(for: .seconds(6))
    try #require(model.forceCandidate != nil)
    model.request()
    let secondCancelled = try #require(model.confirmation)
    model.cancel()
    await model.confirm(secondCancelled)
    #expect(!app.isTerminated && model.forceCandidate == nil)
    model.request()
    let retry = try #require(model.confirmation)
    try #require(!retry.force)
    await model.confirm(retry)
    try await Task.sleep(for: .seconds(6))
    model.request()
    let force = try #require(model.confirmation)
    try #require(force.force && force.target.app === retry.target.app)
    await model.confirm(force)
    try await Task.sleep(for: .seconds(2))
    try #require(app.isTerminated && model.status == "已退出")
    let config = NSWorkspace.OpenConfiguration()
    config.activates = false
    config.createsNewApplicationInstance = true
    config.arguments = ["--allow"]
    let replacement = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
    let newKey = try #require(Identity.read(replacement.processIdentifier)).key
    try #require(newKey != key && replacement.bundleIdentifier == id
                 && replacement.bundleURL?.standardizedFileURL.path == url.standardizedFileURL.path)
    await model.confirm(force)
    #expect(!replacement.isTerminated && !model.canRequest)
    try await Task.sleep(for: .seconds(2))
    model.select(.stable(newKey))
    model.request()
    let clean = try #require(model.confirmation)
    try #require(clean.target.app == replacement && !clean.force)
    await model.confirm(clean)
    try await Task.sleep(for: .seconds(2))
    #expect(replacement.isTerminated && model.status == "已退出")
}

@Test @MainActor func samplingLifecycle() async throws {
    let lifecycle = LifecycleCoordinator()
    let model = MonitorModel(lifecycle: lifecycle)
    #expect(!model.active && model.snapshot == nil)
    await lifecycle.markVerifiedActive()
    for _ in 0..<40 where model.snapshot == nil {
        try await Task.sleep(for: .milliseconds(100))
    }
    let first = try #require(model.snapshot?.system.instant)
    #expect(model.snapshot?.rows.isEmpty == true)
    try await Task.sleep(for: .milliseconds(5300))
    let second = try #require(model.snapshot?.system.instant)
    #expect((4.5...5.5).contains((second - first).secondsValue))
    #expect(model.snapshot?.topProcesses.first?.cpu.number != nil)
    model.setMenuVisible(true)
    model.setWindowVisible(true)
    model.setMenuVisible(false)
    try await Task.sleep(for: .milliseconds(1500))
    let expanded = try #require(model.snapshot)
    #expect(expanded.enumerated && !expanded.topProcesses.isEmpty)
    let interval = try #require(expanded.interval)
    #expect((0.8...1.2).contains(interval.secondsValue))
    await lifecycle.setModuleEnabled(.monitor, enabled: false)
    try await Task.sleep(for: .milliseconds(300))
    #expect(model.snapshot == nil && !model.active)
    await lifecycle.setModuleEnabled(.monitor, enabled: true)
    try await Task.sleep(for: .milliseconds(500))
    let restarted = try #require(model.snapshot)
    #expect(restarted.history.count == 1 && !restarted.topProcesses.isEmpty)
}

@Test func discardedSamplesPreserveBaseline() async throws {
    let lifecycle = LifecycleCoordinator()
    await lifecycle.markVerifiedActive()
    let token = try #require(await lifecycle.beginOperation(module: .monitor, configRevision: 0))
    let sampler = MonitorSampler()
    let key = try #require(Identity.read(getpid())).key
    let first = try #require(await sampler.sample(expanded: false, selected: key, lifecycle: lifecycle, token: token))
    try await Task.sleep(for: .milliseconds(1100))
    let interrupted = Task {
        await sampler.sample(expanded: true, selected: nil, lifecycle: lifecycle, token: token)
    }
    try await Task.sleep(for: .milliseconds(1))
    interrupted.cancel()
    #expect(await interrupted.value == nil)
    await lifecycle.enterSuspension(.sleep)
    let invalid = await sampler.sample(expanded: false, selected: nil, lifecycle: lifecycle, token: token)
    #expect(invalid == nil)
    await lifecycle.leaveSuspension(.sleep)
    await lifecycle.markVerifiedActive()
    let resumed = try #require(await lifecycle.beginOperation(module: .monitor, configRevision: 0))
    try await Task.sleep(for: .milliseconds(1100))
    let last = try #require(await sampler.sample(expanded: false, selected: key, lifecycle: lifecycle, token: resumed))
    #expect(last.interval == last.system.instant - first.system.instant)
    #expect(last.history.map(\.instant) == [first.system.instant, last.system.instant])
    #expect(last.system.cpu.number != nil && last.rows.first?.cpu.number != nil)
}

@Test @MainActor func collapsedSelectionFollowsCurrentKey() async throws {
    let lifecycle = LifecycleCoordinator()
    let model = MonitorModel(lifecycle: lifecycle)
    model.setWindowVisible(true)
    await lifecycle.markVerifiedActive()
    for _ in 0..<60 where model.snapshot?.enumerated != true {
        try await Task.sleep(for: .milliseconds(100))
    }
    let own = try #require(Identity.read(getpid())).key
    let parent = try #require(Identity.read(getppid())).key
    let other = try #require(model.snapshot?.rows.first { $0.id == .stable(parent) })
    model.select(other.id)
    model.setWindowVisible(false)
    for _ in 0..<30 where model.snapshot?.enumerated == true {
        try await Task.sleep(for: .milliseconds(100))
    }
    try #require(model.snapshot?.rows.map(\.id) == [other.id])
    model.select(.stable(own))
    for _ in 0..<65 where model.selected?.id != .stable(own) {
        try await Task.sleep(for: .milliseconds(100))
    }
    #expect(model.snapshot?.rows.map(\.id) == [.stable(own)])
    #expect(model.selected?.id == .stable(own))
}

@Test func trendGeometrySegmentsAndFill() {
    let base = ContinuousClock.now
    let now = Date()
    let size = CGSize(width: 120, height: 40)
    func sample(
        secondsAgo: Double,
        cpu: Reading,
        memory: Reading = .unavailable(.firstSample),
        totalMemory: UInt64 = 1000,
        discontinuity: Bool = false
    ) -> SystemSample {
        SystemSample(
            instant: base - .milliseconds(Int64(secondsAgo * 1000)),
            timestamp: now,
            cpu: cpu,
            memory: memory,
            gpu: .unavailable(.firstSample),
            totalMemory: totalMemory,
            discontinuity: discontinuity
        )
    }

    let history = [
        sample(secondsAgo: 30, cpu: .value(20, unit: "%", source: "test")),
        sample(secondsAgo: 25, cpu: .value(150, unit: "%", source: "test")),
        sample(secondsAgo: 20, cpu: .unavailable(.firstSample)),
        sample(secondsAgo: 18, cpu: .value(40, unit: "%", source: "test")),
        sample(secondsAgo: 10, cpu: .value(-10, unit: "%", source: "test"), discontinuity: true),
        sample(secondsAgo: 5, cpu: .value(50, unit: "%", source: "test")),
        sample(secondsAgo: 0, cpu: .value(25, unit: "%", source: "test"))
    ]
    let snapshot = MonitorSnapshot(
        system: history[history.count - 1],
        interval: .seconds(5),
        rows: [],
        history: history,
        enumerated: false,
        topProcesses: []
    )

    let geometry = TrendGeometry.build(sample: snapshot, key: \.cpu, size: size)
    #expect(geometry.segments.count == 2)
    #expect(geometry.segments[0].count == 2)
    #expect(geometry.segments[1].count == 3)
    #expect(geometry.topY == 0)
    #expect(geometry.segments.flatMap { $0 }.allSatisfy { (0...size.height).contains($0.y) })

    let stroke = geometry.strokePath()
    let fill = geometry.fillPath(bottomY: size.height)
    #expect(!stroke.isEmpty)
    #expect(abs(fill.boundingRect.minY - 0) < 0.001)
    #expect(abs(fill.boundingRect.maxY - size.height) < 0.001)

    let zeroMemoryHistory = [
        sample(secondsAgo: 10, cpu: .value(10, unit: "%", source: "test"), memory: .value(500, unit: "B", source: "test"), totalMemory: 0),
        sample(secondsAgo: 0, cpu: .value(20, unit: "%", source: "test"), memory: .value(600, unit: "B", source: "test"), totalMemory: 0)
    ]
    let zeroMemorySnapshot = MonitorSnapshot(
        system: zeroMemoryHistory[1],
        interval: .seconds(10),
        rows: [],
        history: zeroMemoryHistory,
        enumerated: false,
        topProcesses: []
    )
    let memoryGeometry = TrendGeometry.build(sample: zeroMemorySnapshot, key: \.memory, size: size)
    #expect(memoryGeometry.segments.isEmpty)
    #expect(memoryGeometry.topY == nil)
    #expect(memoryGeometry.fillPath(bottomY: size.height).isEmpty)

    let emptySnapshot = MonitorSnapshot(
        system: history[history.count - 1],
        interval: nil,
        rows: [],
        history: [],
        enumerated: false,
        topProcesses: []
    )
    let emptyGeometry = TrendGeometry.build(sample: emptySnapshot, key: \.cpu, size: size)
    #expect(emptyGeometry.segments.isEmpty && emptyGeometry.topY == nil)
    #expect(emptyGeometry.strokePath().isEmpty && emptyGeometry.fillPath(bottomY: size.height).isEmpty)

    let singleSnapshot = MonitorSnapshot(
        system: history[history.count - 1],
        interval: nil,
        rows: [],
        history: [history[history.count - 1]],
        enumerated: false,
        topProcesses: []
    )
    let singleGeometry = TrendGeometry.build(sample: singleSnapshot, key: \.cpu, size: size)
    #expect(singleGeometry.segments.isEmpty && singleGeometry.topY == nil)
    #expect(singleGeometry.strokePath().isEmpty && singleGeometry.fillPath(bottomY: size.height).isEmpty)
}
