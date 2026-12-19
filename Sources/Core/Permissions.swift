public enum PermissionKind: CaseIterable, Sendable {
    case accessibility, screenRecording, microphone, audioDirectory, textDirectory, notifications, keychain

    public var missingHint: String {
        switch self {
        case .accessibility: "请用框选热键取词。语音输入需授权辅助功能后才能写入。"
        case .screenRecording: "授权屏幕录制后请重新触发框选，旧区域已失效。"
        case .microphone: "停止采集，尽可能保留已有录音。"
        case .audioDirectory: "无法开始录音，请重新选择可写的音频目录。"
        case .textDirectory: "已保留音频，请重新选择文本目录。剪贴板保持不变。"
        case .notifications: "仅通过菜单栏图标提醒。"
        case .keychain: "请解锁钥匙串或重新录入凭证。不会改用其他配置发送。"
        }
    }
}

public enum PermissionStatus: Equatable, Sendable {
    case granted, denied, notDetermined, restricted, unavailable(String)
}

public struct PermissionSnapshot: Sendable {
    public let statuses: [PermissionKind: PermissionStatus]

    public init(statuses: [PermissionKind: PermissionStatus]) {
        self.statuses = Dictionary(uniqueKeysWithValues: PermissionKind.allCases.map {
            ($0, statuses[$0] ?? .unavailable("未检查"))
        })
    }

    public subscript(kind: PermissionKind) -> PermissionStatus {
        statuses[kind] ?? .unavailable("未检查")
    }

    public func missingHint(for kind: PermissionKind) -> String? {
        self[kind] == .granted ? nil : kind.missingHint
    }
}

public protocol PermissionProviderProtocol: Sendable {
    func refreshSnapshot() async -> PermissionSnapshot
    func requestPermission(_ kind: PermissionKind) async -> PermissionStatus
}
