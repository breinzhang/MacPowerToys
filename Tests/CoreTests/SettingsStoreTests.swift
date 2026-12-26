import Foundation
import Testing
@testable import MacPowerToysCore

private func temporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
}

@Test func atomicSettingsRoundTrip() async throws {
    let root = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = SettingsStore(directory: root)
    guard case .loaded(var document) = await store.load() else { Issue.record("初始化失败"); return }
    let file = store.fileURL
    func attributes(_ url: URL) throws -> [FileAttributeKey: Any] {
        try FileManager.default.attributesOfItem(atPath: url.path)
    }
    let original = try attributes(file)
    #expect(try attributes(root)[.posixPermissions] as? Int == 0o700)
    #expect(original[.posixPermissions] as? Int == 0o600)
    #expect(document.schemaVersion == 3)
    let interrupted = root.appending(path: ".interrupted.tmp")
    try Data("{".utf8).write(to: interrupted)
    document.modules[.monitor] = false
    try await store.save(document)
    let replacement = try attributes(file)
    #expect(original[.systemNumber] as? Int == replacement[.systemNumber] as? Int)
    #expect(original[.systemFileNumber] as? Int != replacement[.systemFileNumber] as? Int)
    #expect(replacement[.posixPermissions] as? Int == 0o600)
    #expect(await store.load() == .loaded(document))
    document.pomodoroPreferences.longBreakInterval = 13
    await #expect(throws: SettingsError.invalidDocument) { try await store.save(document) }
    document.pomodoroPreferences.longBreakInterval = 12
    document.pomodoroPreferences.focusMinutes = 0
    #expect(throws: SettingsError.invalidDocument) { try document.validate() }
}

@Test(arguments: [1, 2]) func groupedMigration(version: Int) async throws {
    let root = temporaryDirectory()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = SettingsStore(directory: root)
    let marker = UUID().uuidString
    let old = Data("""
    {"schemaVersion":\(version),"modules":{"monitor":false},"pomodoroPreferences":{"focusMinutes":44},
    "shared":{"localID":"a","remoteID":"b","useRemote":true,"profiles":[
    {"name":"old","baseURL":"https://example.org/v1","apiKey":"\(marker)","modelID":"old-model"}]}}
    """.utf8)
    try old.write(to: store.fileURL)
    let snapshot = Data("{}".utf8)
    try snapshot.write(to: root.appending(path: "pomodoro.json"))
    guard case .migrated(let document, let backup) = await store.load() else { Issue.record("迁移失败"); return }
    let backedUp = try String(contentsOf: backup.appending(path: "settings.json"), encoding: .utf8)
    let sanitized = !backedUp.contains(marker) && !backedUp.contains("apiKey")
    #expect(sanitized)
    #expect(backedUp.contains("localID"))
    #expect(try Data(contentsOf: backup.appending(path: "pomodoro.json")) == snapshot)
    #expect(document.pomodoroPreferences.focusMinutes == 44)
    #expect(document.modules[.monitor] == false)
    for role in AIServiceRole.allCases {
        let config = try #require(document.aiServices[role])
        #expect(config.activeProfileID == nil && config.profiles.isEmpty)
        #expect(config.legacyCandidates.map(\.name) == ["old"])
    }
    let json = try String(contentsOf: store.fileURL, encoding: .utf8)
    for field in ["localID", "remoteID", "useRemote", "old-model", "apiKey", marker] {
        #expect(!json.contains(field))
    }
    #expect(await store.load() == .loaded(document))
}

@Test(arguments: ["{", "{\"schemaVersion\":99}", "{\"schemaVersion\":0}", "{\"schemaVersion\":3}"])
func protectsOriginal(raw: String) async throws {
    let root = temporaryDirectory()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = SettingsStore(directory: root)
    let original = Data(raw.utf8)
    try original.write(to: store.fileURL)
    switch await store.load() {
    case .readOnlyCorrupted: #expect(raw == "{" || raw.contains(":3"))
    case .readOnlyUnsupportedSchema(let version, _): #expect(version == 99 || version == 0)
    default: Issue.record("未进入只读模式")
    }
    await #expect(throws: SettingsError.readOnly) { try await store.save(AppSettingsDocument()) }
    #expect(try Data(contentsOf: store.fileURL) == original)
}

@Test func validatesEndpoints() throws {
    for address in ["http://127.0.0.1:8000/v1", "http://[::1]/v1", "https://localhost", "https://example.org/api/v1"] {
        try EndpointURLValidator.validate(address)
    }
    for address in ["http://localhost", "http://127.1", "http://example.org", "https://user@host",
                    "https://host/x?q", "https://host/#f", "https://host:0", "https://host:65536",
                    "https://host:/v1", "https://host:999999999999999999999999999", "https://host/../v1", "https://host/%252e%252e%252fx",
                    "https://host/v1/models", "https://host/chat/completions/",
                    "https://host/audio/transcriptions", "https://host/v1/v1"] {
        #expect(throws: SettingsError.invalidEndpoint) { try EndpointURLValidator.validate(address) }
    }
}

@Test func changedEndpointDropsReference() {
    var original = AIServiceProfile.localTemplate()
    original.credentialVersion = 2
    original.hasStoredCredential = true
    var edit = original
    edit.baseURLString = "https://example.org/v1"
    let updated = edit.updated(from: original, replacingCredential: false)
    #expect(updated.credentialVersion == 0)
    #expect(!updated.hasStoredCredential)
    #expect(!updated.canActivate)
}

@Test func legacyV3CountdownDefaultsToVisible() throws {
    let data = try JSONEncoder().encode(AppSettingsDocument())
    var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    var preferences = try #require(json["pomodoroPreferences"] as? [String: Any])
    preferences.removeValue(forKey: "showCountdown")
    json["pomodoroPreferences"] = preferences
    let legacy = try JSONSerialization.data(withJSONObject: json)
    let document = try JSONDecoder().decode(AppSettingsDocument.self, from: legacy)
    try document.validate()
    #expect(document.pomodoroPreferences.showCountdown)
}

@Test func loadsV3WithoutDictationPreferences() async throws {
    let root = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = SettingsStore(directory: root)
    guard case .loaded(var document) = await store.load() else { Issue.record("初始化失败"); return }
    document.modules[.dictation] = false
    let data = try JSONEncoder().encode(document)
    var fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    fields.removeValue(forKey: "dictationPreferences")
    try JSONSerialization.data(withJSONObject: fields).write(to: store.fileURL)
    #expect(document.dictationPreferences.polishEnabled)
    #expect(await SettingsStore(directory: root).load() == .loaded(document))
    fields["dictationPreferences"] = [:] as [String: Bool]
    let partial = try JSONSerialization.data(withJSONObject: fields)
    #expect(try JSONDecoder().decode(AppSettingsDocument.self, from: partial) == document)
}

@Test func loadsV3IgnoringRemovedSelectionTranslateHotkey() async throws {
    let root = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = SettingsStore(directory: root)
    guard case .loaded(let document) = await store.load() else { Issue.record("初始化失败"); return }
    let data = try JSONEncoder().encode(document)
    var fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    var hotkeys = try #require(fields["hotkeys"] as? [String: Any])
    hotkeys["selectionTranslate"] = ["keyCode": 17, "carbonModifiers": 0x1800, "display": "⌃⌥T", "enabled": true]
    fields["hotkeys"] = hotkeys
    try JSONSerialization.data(withJSONObject: fields).write(to: store.fileURL)
    #expect(await SettingsStore(directory: root).load() == .loaded(document))
    hotkeys["unknownAction"] = ["keyCode": 1, "carbonModifiers": 0x1800, "display": "⌃⌥S", "enabled": true]
    fields["hotkeys"] = hotkeys
    try JSONSerialization.data(withJSONObject: fields).write(to: store.fileURL)
    guard case .readOnlyCorrupted = await SettingsStore(directory: root).load() else {
        Issue.record("未知快捷键键名应触发只读保护")
        return
    }
}

@Test func loadsV3WithoutScreenCaptureFieldsAndAvoidsHotkeyConflict() async throws {
    let root = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = SettingsStore(directory: root)
    guard case .loaded(let document) = await store.load() else { Issue.record("初始化失败"); return }
    let data = try JSONEncoder().encode(document)
    var fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    var modules = try #require(fields["modules"] as? [String: Any])
    modules.removeValue(forKey: "screenCapture")
    fields["modules"] = modules
    var hotkeys = try #require(fields["hotkeys"] as? [String: Any])
    hotkeys.removeValue(forKey: "screenCapture")
    hotkeys.removeValue(forKey: "scrollingCapture")
    // Simulate a legacy user binding ⌃⌥S to recording so upgraded screenCapture hotkey disables cleanly.
    hotkeys["recording"] = ["keyCode": 1, "carbonModifiers": 0x1800, "display": "⌃⌥S", "enabled": true]
    fields["hotkeys"] = hotkeys
    fields.removeValue(forKey: "screenCapturePreferences")
    try JSONSerialization.data(withJSONObject: fields).write(to: store.fileURL)

    guard case .loaded(let upgraded) = await SettingsStore(directory: root).load() else {
        Issue.record("旧版 v3 升级加载失败")
        return
    }
    #expect(upgraded.modules[.screenCapture] == true)
    #expect(upgraded.hotkeys[.screenCapture]?.enabled == false)
    #expect(upgraded.hotkeys[.scrollingCapture]?.enabled == false)
    #expect(upgraded.screenCapturePreferences == ScreenCapturePreferencesRecord())
}
