import Foundation
import MacPowerToysCore
import Observation

public enum InputMethodRuleStatus: String, Sendable {
    case disabled = "停用"
    case sourceDisabled = "输入源已禁用"
    case active = "生效"
}

extension InputMethodRuleRecord {
    var sourceKey: InputSourceKey { InputSourceKey(sourceID: sourceID, modeID: modeID) }
}

public func evaluateRuleStatus(rule: InputMethodRuleRecord,
                               availableSources: [InputSourceDescriptor]) -> InputMethodRuleStatus {
    guard rule.enabled else { return .disabled }
    return availableSources.count(where: { $0.id == rule.sourceKey }) == 1 ? .active : .sourceDisabled
}

public enum InputMethodRuleError: LocalizedError {
    case duplicateBundleID, ownApplication, invalidBundleID, invalidSourceID, missingRule

    public var errorDescription: String? {
        switch self {
        case .duplicateBundleID: "此应用已有规则，请编辑原规则。"
        case .ownApplication: "无法为本应用添加输入法规则。"
        case .invalidBundleID: "应用缺少有效的 Bundle ID，无法保存。"
        case .invalidSourceID: "请选择有效的输入源。"
        case .missingRule: "找不到该应用的规则。"
        }
    }
}

func validateApplicationID(_ id: String) throws {
    guard !id.isEmpty, id == id.trimmingCharacters(in: .whitespacesAndNewlines)
    else { throw InputMethodRuleError.invalidBundleID }
    guard id.caseInsensitiveCompare(AppIdentity.bundleIdentifier) != .orderedSame
    else { throw InputMethodRuleError.ownApplication }
}

private extension SettingsStore {
    func inputSettings(change: (@Sendable (inout AppSettingsDocument) throws -> Void)?) throws -> AppSettingsDocument {
        var document: AppSettingsDocument
        switch load() {
        case .loaded(let value), .migrated(let value, _): document = value
        case .readOnlyCorrupted, .readOnlyUnsupportedSchema: throw SettingsError.readOnly
        }
        if let change {
            try change(&document)
            try save(document)
        }
        return document
    }
}

@MainActor @Observable
public final class InputMethodRulesController {
    private let store: SettingsStore
    public private(set) var rules: [InputMethodRuleRecord] = []
    public private(set) var moduleEnabled = false
    public private(set) var isReadOnly = false

    var onChange: (@MainActor () -> Void)?

    public init(store: SettingsStore) {
        self.store = store
    }

    private func update(_ change: (@Sendable (inout AppSettingsDocument) throws -> Void)?) async throws {
        do {
            let document = try await store.inputSettings(change: change)
            let changed = rules != document.inputMethodRules || moduleEnabled != (document.modules[.inputMethod] == true)
            rules = document.inputMethodRules
            moduleEnabled = document.modules[.inputMethod] == true
            isReadOnly = false
            if changed { onChange?() }
        } catch SettingsError.readOnly {
            isReadOnly = true
            moduleEnabled = false
            onChange?()
            throw SettingsError.readOnly
        }
    }

    public func reload() async throws {
        try await update(nil)
    }

    public func setModuleEnabled(_ enabled: Bool) async throws {
        try await update { $0.modules[.inputMethod] = enabled }
    }

    public func filteredRules(_ query: String) -> [InputMethodRuleRecord] {
        rules.filter {
            query.isEmpty || $0.displayName.localizedStandardContains(query)
                || $0.bundleID.localizedStandardContains(query) || $0.sourceName.localizedStandardContains(query)
        }
    }

    public func add(_ rule: InputMethodRuleRecord) async throws {
        try validateApplicationID(rule.bundleID)
        guard !rule.sourceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw InputMethodRuleError.invalidSourceID }
        try await update { document in
            guard !document.inputMethodRules.contains(where: { $0.bundleID == rule.bundleID })
            else { throw InputMethodRuleError.duplicateBundleID }
            document.inputMethodRules.append(rule)
        }
    }

    private func edit(_ bundleID: String, change: @Sendable @escaping (inout InputMethodRuleRecord) -> Void) async throws {
        try await update { document in
            guard let index = document.inputMethodRules.firstIndex(where: { $0.bundleID == bundleID })
            else { throw InputMethodRuleError.missingRule }
            change(&document.inputMethodRules[index])
        }
    }

    public func setEnabled(_ enabled: Bool, bundleID: String) async throws {
        try await edit(bundleID) { $0.enabled = enabled }
    }

    public func rebind(_ bundleID: String, to source: InputSourceDescriptor) async throws {
        guard !source.sourceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw InputMethodRuleError.invalidSourceID }
        try await edit(bundleID) {
            $0.sourceID = source.sourceID
            $0.modeID = source.modeID
            $0.sourceName = source.localizedName
        }
    }

    public func remove(_ bundleID: String) async throws {
        try await update { document in
            document.inputMethodRules.removeAll { $0.bundleID == bundleID }
        }
    }
}
