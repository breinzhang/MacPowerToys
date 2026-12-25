import Foundation
import Security
import Testing
import MacPowerToysCore
@testable import AppShell

@Test func isolatedKeychainVersions() async throws {
    let keys = KeychainCredentialStore(servicePrefix: AppIdentity.bundleIdentifier + ".test." + UUID().uuidString)
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let store = SettingsStore(directory: root, credentials: keys)
    let id = UUID()
    let other = UUID()
    defer {
        for role in AIServiceRole.allCases {
            for profileID in [id, other] {
                do { try keys.deleteAll(role: role, profileID: profileID, keeping: nil) }
                catch { Issue.record("测试凭证清理失败") }
            }
        }
        do { try FileManager.default.removeItem(at: root) }
        catch { Issue.record("测试目录清理失败") }
    }
    let missing = KeychainCredentialStore.Failure(status: errSecItemNotFound)
    let seed = UUID().uuidString
    func secret(_ role: AIServiceRole, _ version: Int) -> Data {
        Data("\(seed).\(role.rawValue).\(version)".utf8)
    }
    for role in AIServiceRole.allCases {
        try keys.write(secret(role, 0), role: role, profileID: id, version: 1)
        for version in 1...2 {
            try keys.write(secret(role, version), role: role, profileID: id, version: version)
        }
    }
    for role in AIServiceRole.allCases {
        for version in 1...2 {
            let result = try keys.read(role: role, profileID: id, version: version)
            let matches = result == secret(role, version)
            #expect(matches)
        }
        try keys.deleteAll(role: role, profileID: id, keeping: 2)
        #expect(throws: missing) { try keys.read(role: role, profileID: id, version: 1) }
        _ = try keys.read(role: role, profileID: id, version: 2)
    }
    guard case .loaded = await store.load() else { Issue.record("初始化失败"); return }
    let role = AIServiceRole.translate
    var profile = AIServiceProfile(id: other, name: "A", baseURLString: "https://example.org/v1", modelID: "m")
    try await store.upsertProfile(profile, role: role, newCredential: secret(role, 1))
    try await store.selectActiveProfile(role: role, profileID: other)
    try await store.upsertProfile(profile, role: role, newCredential: secret(role, 2))
    #expect(throws: missing) { try keys.read(role: role, profileID: other, version: 1) }
    let json = try String(contentsOf: store.fileURL, encoding: .utf8)
    let containsSecret = json.contains(seed) || json.contains("apiKey")
    #expect(!containsSecret)
    profile.baseURLString = "https://example.net/v1"
    let changed = try await store.upsertProfile(profile, role: role)
    let config = try #require(changed.aiServices[role])
    #expect(config.activeProfileID == nil)
    #expect(config.profiles.first?.hasStoredCredential == false)
    #expect(config.profiles.first?.credentialVersion == 0)
    #expect(throws: missing) { try keys.read(role: role, profileID: other, version: 2) }
    try await store.upsertProfile(profile, role: role, newCredential: secret(role, 1))
    try await store.deleteProfile(role: role, profileID: other)
    #expect(throws: missing) { try keys.read(role: role, profileID: other, version: 1) }
    _ = try keys.read(role: role, profileID: id, version: 2)

    try FileManager.default.moveItem(at: store.fileURL, to: root.appending(path: "previous"))
    try FileManager.default.createDirectory(at: store.fileURL, withIntermediateDirectories: false)
    await #expect(throws: SettingsError.storage) {
        try await store.upsertProfile(profile, role: role, newCredential: secret(role, 1))
    }
    #expect(throws: missing) { try keys.read(role: role, profileID: other, version: 1) }
}

@Test func localAPIKeyLifecycle() async throws {
    let path = try #require(realpath(URL.temporaryDirectory.path, nil))
    defer { free(path) }
    let root = URL(filePath: String(cString: path)).appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let keys = LocalAPIKeyStore(root: root)
    let store = SettingsStore(directory: root, credentials: keys)
    guard case .loaded = await store.load() else { throw SettingsError.storage }
    let secret = Data(UUID().uuidString.utf8)
    let profile = AIServiceProfile(name: "本地", baseURLString: "http://127.0.0.1:8000/v1", modelID: "local")
    for role in AIServiceRole.allCases {
        try await store.upsertProfile(profile, role: role, newCredential: secret)
        try await store.selectActiveProfile(role: role, profileID: profile.id)
        let reopened = LocalAPIKeyStore(root: root)
        let matches = try reopened.read(role: role, profileID: profile.id, version: 1) == secret
        #expect(matches)
        try await store.upsertProfile(profile, role: role, newCredential: Data(UUID().uuidString.utf8))
        #expect(try reopened.count(role: role) == 1)
        #expect(throws: SettingsError.credentialUnavailable) {
            try reopened.read(role: role, profileID: profile.id, version: 1)
        }
    }
    let saved = try Data(contentsOf: store.fileURL)
    #expect(saved.range(of: secret) == nil)
    for file in try FileManager.default.contentsOfDirectory(at: keys.directory, includingPropertiesForKeys: nil) {
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
    }
    try keys.removeAll(role: .translate)
    #expect(try keys.count(role: .translate) == 0)
    #expect(try keys.count(role: .dictationASR) == 1)
}
