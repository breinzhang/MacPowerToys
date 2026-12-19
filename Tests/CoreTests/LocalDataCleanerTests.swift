import Foundation
import Testing
import MacPowerToysCore

struct LocalDataCleanerTests {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)

    @Test func cancellationAndStopWriting() async throws {
        let files = FileManager.default
        let store = SettingsStore(directory: root.appending(path: "support"))
        defer { try? files.removeItem(at: root) }
        guard case .loaded(let document) = await store.load() else { Issue.record("初始化失败"); return }
        let original = try Data(contentsOf: store.fileURL)
        let saved = [root, store.fileURL.deletingLastPathComponent()].flatMap { directory in
            ["recording.m4a", "text.txt"].map { directory.appending(path: $0) }
        }
        for file in saved { try original.write(to: file) }
        let cleaner = LocalDataCleaner(store: store, revokeNotifications: {})
        #expect(CleanupTarget.allCases.count == 3)
        #expect(try await cleaner.plan().selected.isEmpty)
        let plan = try await cleaner.plan([.settings])
        #expect(await cleaner.execute(plan, confirmed: false).isEmpty)
        #expect(try Data(contentsOf: store.fileURL) == original)
        try await store.save(document)
        #expect(await cleaner.execute(plan, confirmed: true).isEmpty)
        await #expect(throws: SettingsError.readOnly) { try await store.save(document) }
        _ = await store.load()
        #expect(!files.fileExists(atPath: store.fileURL.path))
        for file in saved { #expect(try Data(contentsOf: file) == original) }
    }

    @Test func keepBackupsAndReportFailures() async throws {
        let files = FileManager.default
        let store = SettingsStore(directory: root)
        defer { try? files.removeItem(at: root) }
        _ = await store.load()
        let cleaner = LocalDataCleaner(store: store, revokeNotifications: {})
        let plan = try await cleaner.plan([.pomodoro])
        let timer = plan.path(.pomodoro)
        let backups = plan.path(.backups)
        try files.createDirectory(at: backups, withIntermediateDirectories: false)
        let copy = backups.appending(path: "pomodoro-state.json")
        try Data([42]).write(to: copy)
        try Data([1]).write(to: timer)
        #expect(plan.impacts.contains { $0.contains("旧进度") && $0.contains("保持不变") })
        #expect(await cleaner.execute(plan, confirmed: true).isEmpty)
        #expect(try Data(contentsOf: copy) == Data([42]))
        #expect(!files.fileExists(atPath: timer.path))
        try files.createDirectory(at: timer, withIntermediateDirectories: false)
        let both = try await cleaner.plan([.pomodoro, .backups])
        let failures = await cleaner.execute(both, confirmed: true)
        #expect(failures.count == 1)
        #expect(failures.first?.contains(timer.path) == true)
        #expect(!files.fileExists(atPath: backups.path))
        #expect(files.fileExists(atPath: store.fileURL.path))
    }

    @Test func backupCleanupPreservesUserFiles() async throws {
        let files = FileManager.default
        let store = SettingsStore(directory: root)
        defer { try? files.removeItem(at: root) }
        _ = await store.load()
        let cleaner = LocalDataCleaner(store: store, revokeNotifications: {})
        let plan = try await cleaner.plan([.backups])
        try files.createDirectory(at: plan.path(.backups), withIntermediateDirectories: false)
        let audio = plan.path(.backups).appending(path: "audio.m4a")
        try Data([1, 2]).write(to: audio)
        #expect(await cleaner.execute(plan, confirmed: true).count == 1)
        #expect(try Data(contentsOf: audio) == Data([1, 2]))
    }

    @Test func logFieldsAreClosed() {
        let event = AppLogger(.settings, .save, .storage, since: .now)
        #expect(Mirror(reflecting: event).children.compactMap(\.label) ==
                ["category", "eventCode", "errorCategory", "durationMs"])
        #expect(!Mirror(reflecting: event).children.contains { $0.value is String || $0.value is URL })
        event.record()
    }
}
