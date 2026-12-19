import Foundation
import Observation
import MacPowerToysCore

extension SettingsStore {
    fileprivate func document() throws -> AppSettingsDocument {
        switch load() {
        case .loaded(let document), .migrated(let document, _): return document
        default: throw SettingsError.readOnly
        }
    }

    func setTargetLanguage(_ language: String) throws {
        var settings = try document()
        settings.translationPreferences.targetLanguage = language
        try save(settings)
    }

    func targetLanguage() throws -> String { try document().translationPreferences.targetLanguage }

    fileprivate func savedClient(role: AIServiceRole, draft: AIServiceProfile,
                                 credentials: any CredentialStoreProtocol) throws -> AIServiceClient {
        let settings = try document()
        guard let config = settings.aiServices[role], config.activeProfileID == draft.id,
              let saved = config.profiles.first(where: { $0.id == draft.id }),
              saved.revision == draft.revision, saved.baseURLString == draft.baseURLString else {
            throw AIServiceError.credentialUnavailable
        }
        return try AIServiceClient(role: role, settings: settings, credentials: credentials)
    }

    fileprivate func persist(_ draft: AIServiceProfile, role: AIServiceRole, key: Data?) throws -> AIServiceRoleConfig {
        let current = try document().aiServices[role]?.profiles.first { $0.id == draft.id }
        guard (current?.revision ?? 0) == draft.revision else { throw SettingsError.invalidDocument }
        try upsertProfile(draft, role: role, newCredential: key)
        return try selectActiveProfile(role: role, profileID: draft.id).aiServices[role]!
    }
}

@MainActor @Observable
public final class AIServiceConfigurationModel {
    public enum Selection: Hashable {
        case new, saved(UUID), legacy(Int)
    }

    public let role: AIServiceRole
    private let store: SettingsStore
    private let credentials: any CredentialStoreProtocol
    public private(set) var config = AIServiceRoleConfig()
    public private(set) var selection = Selection.new
    public private(set) var models: [String] = []
    public private(set) var status = ""
    public private(set) var busy = false
    public private(set) var cleanupID: UUID?
    public var draft = AIServiceProfile.localTemplate() {
        didSet {
            if draft.baseURLString != oldValue.baseURLString {
                apiKey = ""
                models = []
                manual = true
            }
        }
    }
    public var apiKey = ""
    public var manual = true

    public init(role: AIServiceRole, store: SettingsStore, credentials: any CredentialStoreProtocol) {
        self.role = role
        self.store = store
        self.credentials = credentials
    }

    public var addressChanged: Bool {
        config.profiles.contains { $0.id == draft.id && $0.baseURLString != draft.baseURLString }
    }

    private func display(_ choice: Selection) {
        apiKey = ""
        models = []
        manual = true
        status = ""
        selection = choice
        switch choice {
        case .saved(let id):
            if let profile = config.profiles.first(where: { $0.id == id }) { draft = profile }
        case .new: draft = .localTemplate()
        case .legacy(let index):
            let old = config.legacyCandidates[index]
            draft = AIServiceProfile(name: old.name, baseURLString: old.baseURLString, modelID: "")
        }
    }

    private func reload() async throws {
        config = try await store.document().aiServices[role]!
        display(config.activeProfileID.map(Selection.saved) ?? .new)
    }

    private func perform(_ operation: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        status = ""
        do { try await operation() }
        catch SettingsError.cleanupRequired {
            cleanupID = draft.id
            try? await reload()
            status = "凭证清理未完成，请重试"
        } catch let error as AIServiceError { status = error.rawValue }
        catch SettingsError.invalidEndpoint { status = AIServiceError.invalidEndpoint.rawValue }
        catch SettingsError.credentialUnavailable { status = AIServiceError.credentialUnavailable.rawValue }
        catch is CancellationError { return }
        catch { status = "配置操作失败，请检查设置并重新加载" }
    }

    public func load() async { await perform { try await reload() } }

    public func select(_ choice: Selection) async {
        await perform {
            switch choice {
            case .saved(let id):
                guard let profile = config.profiles.first(where: { $0.id == id }) else { return }
                if profile.canActivate {
                    config = try await store.selectActiveProfile(role: role, profileID: id).aiServices[role]!
                }
            case .legacy(let index): guard config.legacyCandidates.indices.contains(index) else { return }
            case .new: break
            }
            display(choice)
        }
    }

    private var trimmedKey: String { apiKey.trimmingCharacters(in: .whitespacesAndNewlines) }

    public func save() async {
        guard cleanupID == nil else { return }
        await perform {
            let url = try EndpointURLValidator.validate(draft.baseURLString)
            draft.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
            draft.modelID = draft.modelID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !draft.name.isEmpty, !draft.modelID.isEmpty else {
                status = "请填写配置名称和模型"
                return
            }
            guard !draft.modelID.contains(where: \.isNewline) else {
                status = "模型 ID 不能包含换行符"
                return
            }
            guard EndpointURLValidator.isLoopback(url) || !trimmedKey.isEmpty ||
                    (draft.hasStoredCredential && !addressChanged) else { throw AIServiceError.credentialUnavailable }
            guard trimmedKey.utf8.allSatisfy({ (33...126).contains($0) }) else { throw AIServiceError.credentialUnavailable }
            config = try await store.persist(draft, role: role, key: trimmedKey.isEmpty ? nil : Data(trimmedKey.utf8))
            display(.saved(draft.id))
            status = "已保存并选用"
        }
    }

    public func delete() async {
        guard case .saved(let id) = selection, cleanupID == nil else { return }
        await perform {
            config = try await store.deleteProfile(role: role, profileID: id).aiServices[role]!
            display(config.activeProfileID.map(Selection.saved) ?? .new)
            status = "已删除配置及密钥"
        }
    }

    public func retryCleanup() async {
        guard let cleanupID else { return }
        await perform {
            do { try await store.retryCleanup(role: role, profileID: cleanupID) }
            catch { status = "凭证清理未完成，请重试"; return }
            self.cleanupID = nil
            status = "已完成清理"
        }
    }

    public func checkConnection(refreshModels: Bool) async {
        await perform {
            let snapshot = draft
            let client: AIServiceClient
            if trimmedKey.isEmpty && !addressChanged && draft.hasStoredCredential {
                client = try await store.savedClient(role: role, draft: snapshot, credentials: credentials)
            } else {
                let target = AIServiceProfile(name: draft.name, baseURLString: draft.baseURLString, modelID: draft.modelID)
                client = AIServiceClient(role: role, profile: target, apiKey: trimmedKey)
            }
            let list = try await client.models()
            try Task.checkCancellation()
            guard snapshot == draft else { return }
            if refreshModels {
                models = list
                manual = list.isEmpty || (!draft.modelID.isEmpty && !list.contains(draft.modelID))
                if draft.modelID.isEmpty { draft.modelID = list.first ?? "" }
            }
            status = refreshModels && list.isEmpty ? "模型列表为空，请手动输入" : "连接成功"
        }
    }
}
