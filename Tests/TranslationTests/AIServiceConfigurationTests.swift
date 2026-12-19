import Foundation
import Network
import Testing
import MacPowerToysCore
@testable import MacPowerToysTranslation

private struct DirectoryCredentials: CredentialStoreProtocol {
    let root: URL

    private func directory(_ role: AIServiceRole) -> URL { root.appending(path: role.rawValue) }

    private func entries(_ role: AIServiceRole) throws -> [URL] {
        let directory = directory(role)
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    }

    func count(role: AIServiceRole) throws -> Int { try entries(role).count }

    func removeAll(role: AIServiceRole) throws {
        for url in try entries(role) { try FileManager.default.removeItem(at: url) }
    }

    private func item(_ role: AIServiceRole, _ id: UUID, _ version: Int) -> URL {
        directory(role).appending(path: "\(id.uuidString).\(version)")
    }

    func write(_ data: Data, role: AIServiceRole, profileID: UUID, version: Int) throws {
        try FileManager.default.createDirectory(at: directory(role), withIntermediateDirectories: true)
        try data.write(to: item(role, profileID, version), options: .atomic)
    }

    func read(role: AIServiceRole, profileID: UUID, version: Int) throws -> Data {
        try Data(contentsOf: item(role, profileID, version))
    }

    func delete(role: AIServiceRole, profileID: UUID, version: Int) throws {
        try FileManager.default.removeItem(at: item(role, profileID, version))
    }

    func deleteAll(role: AIServiceRole, profileID: UUID, keeping: Int?) throws {
        for url in try entries(role) where url.deletingPathExtension().lastPathComponent == profileID.uuidString {
            if Int(url.pathExtension) != keeping { try FileManager.default.removeItem(at: url) }
        }
    }
}

@MainActor @Test func independentServiceForms() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let keys = DirectoryCredentials(root: root)
    let store = SettingsStore(directory: root, credentials: keys)
    let forms = AIServiceRole.allCases.map { AIServiceConfigurationModel(role: $0, store: store, credentials: keys) }
    let sharedID = UUID()
    for form in forms {
        await form.load()
        #expect(form.draft.baseURLString == "http://127.0.0.1:8000/v1")
        #expect(form.manual && form.models.isEmpty)
        form.draft = AIServiceProfile(id: sharedID, name: "first", baseURLString: "https://example.org/v1",
                                      modelID: form.role.rawValue)
        form.apiKey = "   "
        await form.save()
        #expect(form.config.profiles.isEmpty)
        form.apiKey = UUID().uuidString
        await form.save()
        #expect(form.apiKey.isEmpty && form.draft.hasStoredCredential)
        await form.select(.new)
        #expect(form.config.activeProfileID == sharedID)
        form.draft.modelID = "second"
        form.apiKey = UUID().uuidString
        await form.save()
        #expect(form.config.activeProfileID == form.draft.id)
        #expect(form.config.profiles.count == 2)
        await form.select(.saved(sharedID))
        #expect(form.config.activeProfileID == sharedID)
        #expect(form.draft.modelID == form.role.rawValue)
        #expect(try keys.count(role: form.role) == 2)
    }
    try await store.setTargetLanguage("法语")
    #expect(try await store.targetLanguage() == "法语")
    for form in forms {
        guard case .loaded(let before) = await store.load() else { Issue.record("读取失败"); return }
        _ = try AIServiceClient(role: form.role, settings: before, credentials: keys)
        form.apiKey = UUID().uuidString
        form.draft.baseURLString = "http://[::1]:8000/v1"
        #expect(form.addressChanged && form.apiKey.isEmpty)
        await form.save()
        #expect(!form.draft.hasStoredCredential && form.draft.credentialVersion == 0)
        #expect(try keys.count(role: form.role) == 1)
        await form.delete()
        #expect(form.config.activeProfileID == nil)
        let other = try #require(form.config.profiles.first)
        await form.select(.saved(other.id))
        await form.delete()
        #expect(try keys.count(role: form.role) == 0)
        guard case .loaded(let after) = await store.load() else { Issue.record("读取失败"); return }
        #expect(after.aiServices[form.role]?.profiles.isEmpty == true)
        #expect(throws: AIServiceError.notConfigured) {
            try AIServiceClient(role: form.role, settings: after, credentials: keys)
        }
        for role in AIServiceRole.allCases where role != form.role {
            #expect(before.aiServices[role] == after.aiServices[role])
            #expect(try keys.count(role: role) == after.aiServices[role]?.profiles.count)
        }
    }
}

@MainActor @Test func legacyRequiresSelection() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let keys = DirectoryCredentials(root: root)
    let store = SettingsStore(directory: root, credentials: keys)
    try Data(#"{"schemaVersion":2,"old":{"name":"legacy","baseURL":"https://example.org/v1"}}"#.utf8)
        .write(to: store.fileURL)
    for role in AIServiceRole.allCases {
        let form = AIServiceConfigurationModel(role: role, store: store, credentials: keys)
        await form.load()
        #expect(form.selection == .new)
        #expect(form.config.legacyCandidates.map(\.name) == ["legacy"])
        await form.select(.legacy(0))
        #expect(form.draft.name == "legacy" && form.draft.modelID.isEmpty)
        #expect(form.apiKey.isEmpty && form.models.isEmpty && form.status.isEmpty)
        #expect(form.config.activeProfileID == nil && form.config.profiles.isEmpty)
    }
}

@MainActor @Test func retryAfterCredentialDirectoryFailure() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let keys = DirectoryCredentials(root: root)
    let store = SettingsStore(directory: root, credentials: keys)
    let form = AIServiceConfigurationModel(role: .translate, store: store, credentials: keys)
    await form.load()
    form.draft.modelID = "model"
    form.apiKey = UUID().uuidString
    await form.save()
    let id = form.draft.id
    let directory = root.appending(path: form.role.rawValue)
    let moved = root.appending(path: "moved")
    try FileManager.default.moveItem(at: directory, to: moved)
    try Data().write(to: directory)
    await form.delete()
    #expect(form.cleanupID == id)
    #expect(form.config.profiles.isEmpty)
    try FileManager.default.removeItem(at: directory)
    try FileManager.default.moveItem(at: moved, to: directory)
    try #require(keys.count(role: .translate) == 1)
    await form.retryCleanup()
    #expect(form.cleanupID == nil)
    #expect(try keys.count(role: .translate) == 0)
}

@MainActor @Test func changingAddressRestoresManualModelInput() async throws {
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
    let listener = try NWListener(using: parameters)
    defer { listener.cancel() }
    let queue = DispatchQueue(label: "TranslationTests.models")
    listener.newConnectionHandler = { connection in
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { _, _, _, _ in
            let body = #"{"data":[{"id":"first"}]}"#
            let response = "HTTP/1.1 200 OK\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
            connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
    }
    let states = AsyncStream<NWListener.State> { continuation in
        listener.stateUpdateHandler = { continuation.yield($0) }
    }
    listener.start(queue: queue)
    for await state in states {
        if case .failed(let error) = state { throw error }
        if case .ready = state { break }
    }
    let port = try #require(listener.port)
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    let keys = DirectoryCredentials(root: root)
    let store = SettingsStore(directory: root, credentials: keys)
    let form = AIServiceConfigurationModel(role: .translate, store: store, credentials: keys)
    form.draft.baseURLString = "http://127.0.0.1:\(port.rawValue)/v1"
    await form.checkConnection(refreshModels: true)
    try #require(form.models == ["first"] && !form.manual)
    form.draft.baseURLString = "http://127.0.0.1:\(port.rawValue)/other"
    #expect(form.models.isEmpty && form.manual)
}

@MainActor @Test func normalizeProfileBeforeSaving() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let keys = DirectoryCredentials(root: root)
    let store = SettingsStore(directory: root, credentials: keys)
    let form = AIServiceConfigurationModel(role: .dictationASR, store: store, credentials: keys)
    await form.load()
    form.draft.name = " \t识别\n"
    form.draft.modelID = "\n speech-model \r\n"
    await form.save()
    let saved = try #require(form.config.profiles.first)
    #expect(saved.name == "识别" && saved.modelID == "speech-model")
    form.draft.modelID = "speech\r\nmodel"
    await form.save()
    #expect(form.status == "模型 ID 不能包含换行符")
    guard case .loaded(let settings) = await store.load() else { Issue.record("读取失败"); return }
    #expect(settings.aiServices[.dictationASR]?.profiles == [saved])
}
