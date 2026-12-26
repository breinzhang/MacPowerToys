public enum ModuleID: String, CaseIterable, Codable, Sendable {
    case inputMethod, monitor, translation, dictation, recording, pomodoro, screenCapture
}

public enum SettingsSection: String, CaseIterable, Sendable {
    case general, inputMethod, monitor, translation, dictation, recording, pomodoro, screenCapture

    public var module: ModuleID? { ModuleID(rawValue: rawValue) }
    public var title: String {
        switch self {
        case .general: "通用"
        case .inputMethod: "输入法"
        case .monitor: "系统监控"
        case .translation: "划词翻译"
        case .dictation: "语音输入"
        case .recording: "录音"
        case .pomodoro: "番茄钟"
        case .screenCapture: "屏幕截图"
        }
    }
}

public struct ProcessSummary: Identifiable, Sendable {
    public let id: Int32
    public let name: String
    public let cpu: Double

    public init(id: Int32, name: String, cpu: Double) {
        self.id = id
        self.name = name
        self.cpu = cpu
    }
}

public enum Metric: String, CaseIterable, Sendable {
    case cpu = "CPU", memory = "内存", gpu = "GPU"
}

public struct MainMenuPresentationState: Sendable {
    public let monitorEnabled: Bool
    public let pomodoroEnabled: Bool
    public let timerSeconds: Int?
    public let processes: [ProcessSummary]
    public let trends: [Metric: [Double]]

    public init(_ state: AppShellState) {
        monitorEnabled = state.enabled.contains(.monitor)
        pomodoroEnabled = state.enabled.contains(.pomodoro)
        timerSeconds = pomodoroEnabled && state.showTimer ? state.remainingSeconds : nil
        processes = monitorEnabled ? Array(state.processes.sorted { $0.cpu > $1.cpu }.prefix(10)) : []
        trends = monitorEnabled ? state.trends : [:]
    }
}

public struct AppShellState: Sendable {
    public var enabled = Set(ModuleID.allCases)
    public var hotkeys = Dictionary(uniqueKeysWithValues: HotkeyAction.allCases.map { ($0, $0.defaultCombo) })
    public var remainingSeconds: Int?
    public var showTimer = true
    public var processes: [ProcessSummary] = []
    public var trends: [Metric: [Double]] = [:]
    public var menu: MainMenuPresentationState { .init(self) }

    public init() {}
}
