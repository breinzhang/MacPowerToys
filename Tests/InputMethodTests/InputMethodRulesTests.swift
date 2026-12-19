import Carbon
import SwiftUI
import Foundation
import Testing
import MacPowerToysCore
@testable import MacPowerToysInputMethod

@MainActor
struct InputMethodRulesTests {
    @Test func applicationDiscoveryAndSettingsLayout() throws {
        let url = try #require(NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.finder"))
        let app = try InstalledApplicationDiscovery.application(at: url)
        #expect(app.id == "com.apple.finder")
        #expect(!app.name.isEmpty)
        #expect(app.icon.isValid)
        let running = InstalledApplicationDiscovery.running()
        #expect(Set(running.map(\.id)).count == running.count)
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let view = NSHostingView(rootView: InputMethodSettingsView(store: SettingsStore(directory: root)))
        view.frame = NSRect(x: 0, y: 0, width: 640, height: 480)
        view.layoutSubtreeIfNeeded()
        #expect(!view.subviews.isEmpty)
    }

    @Test func applicationNamesAndSelfExclusion() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        func application(_ filename: String, id: String, displayName: String, name: String) throws -> InstalledApplication {
            let url = root.appending(path: "\(filename).app")
            let contents = url.appending(path: "Contents")
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            let info = ["CFBundleIdentifier": id, "CFBundleDisplayName": displayName, "CFBundleName": name,
                        "CFBundlePackageType": "APPL"]
            try PropertyListEncoder().encode(info).write(to: contents.appending(path: "Info.plist"))
            return try InstalledApplicationDiscovery.application(at: url)
        }
        let named = try application("First", id: "org.example.first", displayName: "  ", name: " 名称 ")
        #expect(named.name == "名称")
        let fallback = try application("Second", id: "org.example.second", displayName: "", name: "  ")
        #expect(fallback.name == "Second")
        #expect(throws: InputMethodRuleError.ownApplication) {
            _ = try application("Self", id: AppIdentity.bundleIdentifier, displayName: "自身", name: "自身")
        }
        let controller = InputMethodRulesController(store: SettingsStore(directory: root))
        let rule = InputMethodRuleRecord(bundleID: AppIdentity.bundleIdentifier, displayName: "自身",
                                         sourceID: "com.apple.keylayout.ABC", sourceName: "ABC")
        await #expect(throws: InputMethodRuleError.ownApplication) { try await controller.add(rule) }
        try await controller.reload()
        #expect(controller.rules.isEmpty)
    }

    @Test func selectableSources() throws {
        let catalog = TISInputSourceCatalog()
        let sources = catalog.enumerate()
        #expect(!sources.isEmpty)
        #expect(Set(sources.map(\.id)).count == sources.count)
        for source in sources {
            #expect(!source.sourceID.isEmpty)
            let reference = try #require(catalog.lookup(source.id))
            for property in [kTISPropertyInputSourceIsEnabled, kTISPropertyInputSourceIsSelectCapable] {
                let value = try #require(TISGetInputSourceProperty(reference, property))
                #expect(Unmanaged<CFBoolean>.fromOpaque(value).takeUnretainedValue() == kCFBooleanTrue)
            }
            #expect(!source.isInputMode || source.modeID != nil)
            #expect(!source.isInputMode || !source.isKeyboardLayout)
        }
    }

    @Test func exactMatchAndRecovery() throws {
        let catalog = TISInputSourceCatalog()
        let source = try #require(catalog.sources.first)
        var rule = InputMethodRuleRecord(bundleID: "org.example.one", displayName: "应用", sourceID: source.sourceID,
                                         modeID: source.modeID, sourceName: source.localizedName)
        let original = rule
        let remaining = catalog.sources.filter { $0.id != source.id }
        #expect(evaluateRuleStatus(rule: rule, availableSources: remaining) == .sourceDisabled)
        #expect(rule == original)
        rule.enabled = false
        #expect(evaluateRuleStatus(rule: rule, availableSources: remaining) == .disabled)
        rule.enabled = true
        #expect(evaluateRuleStatus(rule: rule, availableSources: catalog.enumerate()) == .active)
        rule.modeID = source.modeID == nil ? UUID().uuidString : nil
        #expect(catalog.lookup(rule.sourceKey) == nil)
        #expect(evaluateRuleStatus(rule: rule, availableSources: catalog.sources) == .sourceDisabled)
    }

    @Test func persistentRules() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SettingsStore(directory: root)
        let controller = InputMethodRulesController(store: store)
        try await controller.reload()
        let catalog = TISInputSourceCatalog()
        let source = try #require(catalog.sources.first)
        var first = InputMethodRuleRecord(bundleID: "org.example.one", displayName: "同名应用",
                                          sourceID: UUID().uuidString, sourceName: source.localizedName)
        try await controller.add(first)
        await #expect(throws: InputMethodRuleError.duplicateBundleID) { try await controller.add(first) }
        var second = first
        second.bundleID = "org.example.two"
        try await controller.add(second)
        #expect(controller.filteredRules("同名").count == 2)
        #expect(controller.filteredRules("TWO") == [second])
        first.bundleID = " "
        await #expect(throws: InputMethodRuleError.invalidBundleID) { try await controller.add(first) }
        first.bundleID = "org.example.three"
        first.sourceID = ""
        await #expect(throws: InputMethodRuleError.invalidSourceID) { try await controller.add(first) }
        guard case .loaded(var document) = await store.load() else { Issue.record("加载失败"); return }
        document.modules[.monitor] = false
        try await store.save(document)
        try await controller.setModuleEnabled(false)
        try await controller.setEnabled(false, bundleID: second.bundleID)
        let restarted = InputMethodRulesController(store: SettingsStore(directory: root))
        try await restarted.reload()
        #expect(!restarted.moduleEnabled)
        #expect(restarted.rules == controller.rules)
        #expect(restarted.rules[1].enabled == false)
        #expect(restarted.rules[1].sourceID == second.sourceID)
        try await restarted.rebind(second.bundleID, to: source)
        try await restarted.setEnabled(true, bundleID: second.bundleID)
        try await restarted.remove("org.example.one")
        guard case .loaded(let saved) = await store.load() else { Issue.record("读回失败"); return }
        #expect(saved.modules[.monitor] == false)
        #expect(saved.aiServices == document.aiServices)
        #expect(saved.inputMethodRules.count == 1)
        let rebound = try #require(saved.inputMethodRules.first)
        #expect(rebound.sourceKey == source.id)
        #expect(evaluateRuleStatus(rule: rebound, availableSources: catalog.sources) == .active)
    }

    @Test func readOnlyProtection() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SettingsStore(directory: root)
        let controller = InputMethodRulesController(store: store)
        try await controller.reload()
        let data = Data(#"{"schemaVersion":999}"#.utf8)
        try data.write(to: store.fileURL)
        await #expect(throws: SettingsError.readOnly) { try await controller.setModuleEnabled(false) }
        #expect(controller.isReadOnly)
        await #expect(throws: SettingsError.readOnly) { try await controller.reload() }
        #expect(try Data(contentsOf: store.fileURL) == data)
    }
}
