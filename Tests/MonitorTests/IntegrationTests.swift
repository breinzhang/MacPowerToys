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
    let first = await sampler.sample(expanded: true, selected: nil)
    #expect(first.topProcesses.isEmpty)
    try await Task.sleep(for: .seconds(1))
    let sample = await sampler.sample(expanded: true, selected: nil)
    let gpu = try #require(sample.system.gpu.number)
    print("GPU=\(gpu)% rows=\(sample.rows.count)")
    #expect((0...100).contains(gpu))
    #expect(sample.system.cpu.number != nil && sample.system.memory.number != nil)
    #expect(sample.coverage == 0)
    #expect(sample.rows.allSatisfy { $0.gpu == .unavailable(.unsupported("系统未开放公开逐进程 GPU 归因接口")) })
    #expect(!sample.topProcesses.isEmpty && sample.topProcesses.count <= 10)
    let unknown = try #require(first.rows.first)
    let known = try #require(sample.topProcesses.first)
    for order in [SortOrder.forward, .reverse] {
        #expect(ProcessSort(column: .cpu, order: order).precedes(known, unknown))
    }
    let key = try #require(Identity.read(getpid())).key
    let collapsed = await sampler.sample(expanded: false, selected: key)
    #expect(collapsed.rows.map(\.id) == [.stable(key)])
    #expect((2...3).contains(collapsed.history.count))
    #expect(collapsed.history.last?.instant == collapsed.system.instant)
}

@Test func protectedProcesses() throws {
    let pids = try #require(Identity.allPIDs())
    var checked = Set<pid_t>()
    for pid in pids {
        let identity = Identity.read(pid)
        if pid == 1 || pid == getpid() || ["Finder", "Dock"].contains(identity?.name ?? "")
            || Identity.path(pid)?.hasPrefix("/System/") == true {
            #expect((try? ProcessTerminationPolicy.inspect(pid)) == nil)
            checked.insert(pid)
        }
    }
    #expect(checked.contains(1) && checked.contains(getpid()) && checked.count > 2)
}

@MainActor
private func disposableApp() async throws -> NSRunningApplication {
    let id = "local.monitor.test." + UUID().uuidString
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent(".build/\(id).app")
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
    let app = try await disposableApp()
    let url = try #require(app.bundleURL)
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
            if model.canRequest { return }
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
    try #require(newKey != key && replacement.bundleURL == url)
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
    #expect(restarted.history.count == 1 && restarted.topProcesses.isEmpty)
}
