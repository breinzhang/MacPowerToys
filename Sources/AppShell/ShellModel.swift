import SwiftUI
import MacPowerToysCore

extension HotkeyAction {
    var title: String {
        switch self {
        case .selectionTranslate: "选文翻译"
        case .ocrTranslate: "区域 OCR 翻译"
        case .dictation: "语音输入"
        case .recording: "保存录音"
        }
    }
}

@MainActor @Observable
final class ShellModel {
    private(set) var state: AppShellState {
        didSet { onChange?(state.menu) }
    }
    var onChange: ((MainMenuPresentationState) -> Void)?
    var recordingKey: HotkeyAction?
    var error: String?
    private let manager: any HotkeyRegistering

    init(state: AppShellState, manager: any HotkeyRegistering) {
        self.state = state
        self.manager = manager
        for action in HotkeyAction.allCases where state.enabled.contains(action.module) {
            do {
                try manager.replace(action, with: state.hotkeys[action])
            } catch {
                self.state.hotkeys[action]?.enabled = false
                self.error = action.title + "快捷键不可用，请重新录制。"
            }
        }
    }

    func preview(_ visible: Bool) {
        state.remainingSeconds = visible ? 1500 : nil
    }

    func setModule(_ module: ModuleID, enabled: Bool) {
        let actions = HotkeyAction.allCases.filter { $0.module == module }
        do {
            for action in actions {
                try manager.replace(action, with: enabled ? state.hotkeys[action] : nil)
            }
        } catch {
            for action in actions {
                try? manager.replace(action, with: enabled ? nil : state.hotkeys[action])
            }
            self.error = "快捷键注册失败，请检查快捷键。模块状态未更改。"
            return
        }
        if enabled {
            state.enabled.insert(module)
        } else {
            state.enabled.remove(module)
            if module == .pomodoro { preview(false) }
        }
        error = nil
    }

    func bind(_ action: HotkeyAction, to combo: KeyCombo) {
        recordingKey = nil
        do {
            try HotkeyConflictValidator.validate(combo, for: action, in: state.hotkeys)
            if state.enabled.contains(action.module) {
                try manager.replace(action, with: combo)
            }
            state.hotkeys[action] = combo
            error = nil
        } catch HotkeyError.conflict(let other) {
            error = "与“\(other.title)”冲突，已保留原快捷键。"
        } catch {
            self.error = "快捷键不可用，已保留原快捷键。"
        }
    }
}
