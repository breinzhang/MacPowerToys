import SwiftUI
import MacPowerToysCore

public struct InputMethodSettingsView: View {
    @State private var controller: InputMethodRulesController
    @State private var catalog = TISInputSourceCatalog()
    @State private var reloadGeneration = 0
    @State private var query = ""
    @State private var adding = false
    @State private var removal: InputMethodRuleRecord?
    @State private var failure: String?

    public init(store: SettingsStore) {
        _controller = State(initialValue: InputMethodRulesController(store: store))
    }

    public init(controller: InputMethodRulesController) {
        _controller = State(initialValue: controller)
    }

    public var body: some View {
        Form {
            Section {
                Toggle("启用应用输入法规则", isOn: Binding(get: { controller.moduleEnabled }, set: { value in
                    perform { try await controller.setModuleEnabled(value) }
                }))
                if controller.isReadOnly { Text("设置为只读，无法修改规则。") }
                if let failure { Text(failure).foregroundStyle(.red) }
            }
            Section("应用规则") {
                HStack {
                    TextField("搜索应用、Bundle ID 或输入源", text: $query)
                    Button("添加规则", systemImage: "plus") { adding = true }
                }
                let rules = controller.filteredRules(query)
                if rules.isEmpty {
                    ContentUnavailableView(query.isEmpty ? "暂无规则" : "没有匹配的规则", systemImage: "keyboard")
                }
                ForEach(rules, id: \.bundleID) { rule in
                    row(rule)
                }
            }
        }
        .formStyle(.grouped)
        .disabled(controller.isReadOnly)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            reloadGeneration += 1
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            reloadGeneration += 1
        }
        .task(id: reloadGeneration) {
            catalog.enumerate()
            do {
                try await controller.reload()
                failure = nil
            } catch { failure = errorMessage(error) }
        }
        .sheet(isPresented: $adding) {
            AddRuleView(controller: controller, catalog: catalog) { query = "" }
        }
        .confirmationDialog("移除应用规则？", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), presenting: removal) { rule in
            Button("移除", role: .destructive) { perform { try await controller.remove(rule.bundleID) } }
            Button("取消", role: .cancel) {}
        } message: { rule in
            Text("\(rule.displayName)（\(rule.bundleID)）")
        }
    }

    private func row(_ rule: InputMethodRuleRecord) -> some View {
        let status = evaluateRuleStatus(rule: rule, availableSources: catalog.sources)
        let identity = "\(rule.displayName)，\(rule.bundleID)"
        return VStack(alignment: .leading) {
            HStack {
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: rule.bundleID) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                        .resizable().frame(width: 28, height: 28).accessibilityHidden(true)
                } else {
                    Image(systemName: "app").accessibilityHidden(true)
                }
                VStack(alignment: .leading) {
                    Text(rule.displayName)
                    Text(rule.bundleID).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(status.rawValue)
                Toggle("启用 \(identity)", isOn: Binding(get: { rule.enabled }, set: { value in
                    perform { try await controller.setEnabled(value, bundleID: rule.bundleID) }
                })).labelsHidden().toggleStyle(.switch)
                Button("移除 \(identity)", systemImage: "trash", role: .destructive) { removal = rule }
                    .labelStyle(.iconOnly).help("移除规则")
            }
            Picker("输入源", selection: Binding(get: { rule.sourceKey }, set: { key in
                guard let source = catalog.sources.first(where: { $0.id == key }) else { return }
                perform { try await controller.rebind(rule.bundleID, to: source) }
            })) {
                if !catalog.sources.contains(where: { $0.id == rule.sourceKey }) {
                    Text(rule.sourceName).tag(rule.sourceKey).disabled(true)
                }
                sourceOptions(catalog.sources)
            }
            .pickerStyle(.menu)
            .accessibilityLabel("为 \(identity) 选择输入源")
        }
    }

    private func perform(_ action: @MainActor @escaping () async throws -> Void) {
        Task {
            do {
                try await action()
                failure = nil
            } catch { failure = errorMessage(error) }
        }
    }
}

private func errorMessage(_ error: Error) -> String? {
    if error as? SettingsError == .readOnly { return nil }
    return (error as? InputMethodRuleError)?.errorDescription ?? "无法保存设置，请检查文件访问权限。"
}

private func sourceOptions(_ sources: [InputSourceDescriptor]) -> some View {
    ForEach(sources) { source in
        let ambiguous = sources.count(where: { $0.localizedName == source.localizedName }) > 1
        let suffix = [source.sourceID, source.modeID].compactMap { $0 }.joined(separator: " / ")
        Text(ambiguous ? "\(source.localizedName)（\(suffix)）" : source.localizedName).tag(source.id)
    }
}

private struct AddRuleView: View {
    let controller: InputMethodRulesController
    let catalog: TISInputSourceCatalog
    let onAdded: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var apps: [InstalledApplication] = []
    @State private var appID: String?
    @State private var sourceID: InputSourceKey?
    @State private var failure: String?

    var body: some View {
        Form {
            Section("添加规则") {
                Picker("应用", selection: $appID) {
                    Text("选择应用").tag(nil as String?)
                    ForEach(apps) { app in
                        Label {
                            Text("\(app.name)（\(app.id)）")
                        } icon: {
                            Image(nsImage: app.icon).resizable().frame(width: 16, height: 16)
                        }.tag(app.id)
                    }
                }
                Button("选择其他应用…") {
                    Task {
                        do {
                            guard let app = try await InstalledApplicationDiscovery.choose() else { return }
                            if !apps.contains(where: { $0.id == app.id }) { apps.append(app) }
                            failure = nil
                            appID = app.id
                        } catch { failure = errorMessage(error) }
                    }
                }
                Picker("输入源", selection: $sourceID) {
                    Text(catalog.sources.isEmpty ? "没有可选输入源" : "选择输入源").tag(nil as InputSourceKey?)
                    sourceOptions(catalog.sources)
                }
                if let failure { Text(failure).foregroundStyle(.red) }
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("添加") { save() }.keyboardShortcut(.defaultAction)
                    .disabled(appID == nil || sourceID == nil)
            }
        }
        .pickerStyle(.menu)
        .formStyle(.grouped)
        .frame(minWidth: 460, minHeight: 340)
        .onAppear { apps = InstalledApplicationDiscovery.running() }
        .onChange(of: appID) { failure = nil }
        .onChange(of: catalog.sources) {
            if !catalog.sources.contains(where: { $0.id == sourceID }) { sourceID = nil }
        }
    }

    private func save() {
        guard let app = apps.first(where: { $0.id == appID }),
              let source = catalog.sources.first(where: { $0.id == sourceID }) else { return }
        let rule = InputMethodRuleRecord(bundleID: app.id, displayName: app.name, sourceID: source.sourceID,
                                         modeID: source.modeID, sourceName: source.localizedName)
        Task {
            do {
                try await controller.add(rule)
                onAdded()
                dismiss()
            } catch {
                if controller.isReadOnly { dismiss() }
                failure = errorMessage(error)
            }
        }
    }
}
