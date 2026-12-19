import Foundation
import Darwin

public enum CleanupTarget: String, CaseIterable, Sendable {
    case settings = "应用配置"
    case pomodoro = "番茄钟进度与今日计数"
    case backups = "各版备份"

    var filename: String {
        switch self {
        case .settings: "settings.json"
        case .pomodoro: "pomodoro-state.json"
        case .backups: "backups"
        }
    }
}

public struct CleanupPlan: Sendable {
    fileprivate let store: SettingsStore
    public let selected: Set<CleanupTarget>
    public let credentialCount: Int

    public func path(_ target: CleanupTarget) -> URL {
        store.fileURL.deletingLastPathComponent().appending(path: target.filename)
    }

    public var impacts: [String] {
        var lines = ["不会清理已保存的音频及转写稿文件。"]
        if selected.contains(.settings) {
            lines.append("移除所有设置及关联的 \(credentialCount) 项配置凭证，清理后退出应用。")
        }
        if selected.contains(.pomodoro) {
            lines.append("重置番茄钟进度与今日计数。")
            if !selected.contains(.backups) { lines.append("未勾选的备份保持不变，其中仍可能包含旧进度。") }
        }
        if selected.contains(.backups) { lines.append("移除各版备份后无法从中恢复数据。") }
        if !selected.isEmpty { lines.append("撤销本应用待发和已投递的通知。") }
        return lines
    }
}

public actor LocalDataCleaner {
    private let store: SettingsStore
    private let revokeNotifications: @Sendable () async -> Void

    public init(store: SettingsStore, revokeNotifications: @escaping @Sendable () async -> Void) {
        self.store = store
        self.revokeNotifications = revokeNotifications
    }

    public func plan(_ selected: Set<CleanupTarget> = []) async throws -> CleanupPlan {
        let count = selected.contains(.settings) ? try await store.credentialCount() : 0
        return CleanupPlan(store: store, selected: selected, credentialCount: count)
    }

    private func removeBackups(_ directory: URL) throws {
        let files = FileManager.default
        for child in try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            let type = try files.attributesOfItem(atPath: child.path)[.type] as? FileAttributeType
            if type == .typeDirectory {
                try removeBackups(child)
            } else if type == .typeRegular && child.pathExtension == "json" {
                guard unlink(child.path) == 0 else { throw SettingsError.storage }
            } else {
                throw SettingsError.storage
            }
        }
        guard rmdir(directory.path) == 0 else { throw SettingsError.storage }
    }

    public func execute(_ plan: CleanupPlan, confirmed: Bool) async -> [String] {
        guard confirmed, !plan.selected.isEmpty else { return [] }
        guard plan.store === store else { return ["清理计划已失效。"] }
        let start = ContinuousClock.now
        if plan.selected.contains(.settings) { await store.stopWriting() }
        await revokeNotifications()
        var failures: [String] = []
        for target in CleanupTarget.allCases where plan.selected.contains(target) {
            let url = plan.path(target)
            do {
                let files = FileManager.default
                let type = try files.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
                guard type == (target == .backups ? .typeDirectory : .typeRegular) else { throw SettingsError.storage }
                if target == .backups {
                    try removeBackups(url)
                } else if unlink(url.path) != 0 {
                    throw SettingsError.storage
                }
            } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
                continue
            } catch {
                failures.append("无法移除\(target.rawValue)（\(url.path)）。")
            }
        }
        if plan.selected.contains(.settings) {
            let count = await store.removeCredentials()
            if count > 0 { failures.append("有 \(count) 组配置凭证未能移除，请解锁钥匙串后重试。") }
        }
        if !failures.isEmpty { AppLogger(.cleanup, .remove, .partial, since: start).record() }
        return failures
    }
}
