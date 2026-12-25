import SwiftUI
import MacPowerToysCore

public struct AIServiceConfigurationSection: View {
    @Bindable private var model: AIServiceConfigurationModel
    @State private var confirming = false

    public init(model: AIServiceConfigurationModel) { self.model = model }

    public var body: some View {
        Section("AI 服务配置") {
            Picker("当前配置", selection: Binding(get: { model.selection }, set: { choice in
                Task { await model.select(choice) }
            })) {
                ForEach(model.config.profiles) { profile in
                    Text(profile.name).tag(AIServiceConfigurationModel.Selection.saved(profile.id))
                }
                ForEach(model.config.legacyCandidates.indices, id: \.self) { index in
                    Text("\(model.config.legacyCandidates[index].name)（旧配置，需重新选择）")
                        .tag(AIServiceConfigurationModel.Selection.legacy(index))
                }
                Text("新增配置").tag(AIServiceConfigurationModel.Selection.new)
            }.pickerStyle(.menu)
            if model.selection != model.config.activeProfileID.map(AIServiceConfigurationModel.Selection.saved) {
                Text("保存后选用此配置。当前生效的配置保持不变。").foregroundStyle(.secondary)
            }
            TextField("配置名称", text: $model.draft.name)
            TextField("Base URL", text: $model.draft.baseURLString)
            SecureField("API Key", text: $model.apiKey, prompt: Text(model.draft.hasStoredCredential && !model.addressChanged ? "••••••••" : "输入 API Key"))
            if model.draft.hasStoredCredential {
                Text(model.addressChanged ? "地址已更改，保存后将清除旧密钥" :
                     "API Key 保存在本机。留空保留原值，输入新值后保存即可替换。")
                    .foregroundStyle(.secondary)
            }
            Toggle("手动输入模型", isOn: $model.manual).disabled(model.models.isEmpty)
            if model.manual || model.models.isEmpty {
                TextField("模型", text: $model.draft.modelID)
            } else {
                Picker("模型", selection: $model.draft.modelID) {
                    ForEach(model.models, id: \.self) { Text($0).tag($0) }
                    if !model.models.contains(model.draft.modelID) {
                        Text(model.draft.modelID).tag(model.draft.modelID)
                    }
                }.pickerStyle(.menu)
            }
            HStack {
                Button("刷新模型") { Task { await model.checkConnection(refreshModels: true) } }
                Button("测试连接") { Task { await model.checkConnection(refreshModels: false) } }
                Button("保存配置") { Task { await model.save() } }.disabled(model.cleanupID != nil)
                if case .saved = model.selection {
                    Button("删除配置", role: .destructive) { confirming = true }
                        .disabled(model.cleanupID != nil)
                        .confirmationDialog("删除此配置并清除其密钥？", isPresented: $confirming, titleVisibility: .visible) {
                            Button("删除配置和密钥", role: .destructive) { Task { await model.delete() } }
                            Button("取消", role: .cancel) {}
                        }
                }
            }
            if !model.status.isEmpty { Text(model.status) }
            if model.cleanupID != nil { Button("重试清理") { Task { await model.retryCleanup() } } }
        }.disabled(model.busy)
    }
}

public struct TranslationSettingsView: View {
    @State private var model: AIServiceConfigurationModel
    private let store: SettingsStore
    private let languages = ["简体中文", "英语", "日语"]
    @State private var language = "简体中文"
    @State private var custom = ""
    @State private var status = ""

    public init(store: SettingsStore, credentials: any CredentialStoreProtocol) {
        self.store = store
        _model = State(initialValue: AIServiceConfigurationModel(role: .translate, store: store, credentials: credentials))
    }

    public var body: some View {
        Form {
            AIServiceConfigurationSection(model: model)
            Section("翻译") {
                Picker("目标语言", selection: $language) {
                    ForEach(languages + ["自定义"], id: \.self) { Text($0).tag($0) }
                }.pickerStyle(.menu)
                if language == "自定义" { TextField("自定义语言", text: $custom) }
                Button("保存目标语言") {
                    let value = (language == "自定义" ? custom : language).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !value.isEmpty else { status = "请输入目标语言"; return }
                    Task {
                        do { try await store.setTargetLanguage(value); status = "已保存目标语言" }
                        catch { status = "目标语言保存失败" }
                    }
                }
                if !status.isEmpty { Text(status) }
            }
        }.formStyle(.grouped).task {
            await model.load()
            guard let value = try? await store.targetLanguage() else { status = "目标语言读取失败"; return }
            language = languages.contains(value) ? value : "自定义"
            if language == "自定义" { custom = value }
        }
    }
}

public struct DualRoleAISettingsView: View {
    public enum Feature { case dictation, recording }
    @State private var recognition: AIServiceConfigurationModel
    @State private var polish: AIServiceConfigurationModel
    @State private var polishing = false

    public init(feature: Feature, store: SettingsStore, credentials: any CredentialStoreProtocol) {
        _recognition = State(initialValue: AIServiceConfigurationModel(
            role: feature == .dictation ? .dictationASR : .recordingASR, store: store, credentials: credentials))
        _polish = State(initialValue: AIServiceConfigurationModel(
            role: feature == .dictation ? .dictationPolish : .recordingPolish, store: store, credentials: credentials))
    }

    public var body: some View {
        Form {
            Picker("角色", selection: $polishing) {
                Text("识别").tag(false)
                Text("润色").tag(true)
            }.pickerStyle(.segmented)
            AIServiceConfigurationSection(model: polishing ? polish : recognition).id(polishing)
        }.formStyle(.grouped).task {
            await recognition.load()
            await polish.load()
        }
    }
}
