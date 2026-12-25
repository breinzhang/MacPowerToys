import Foundation
import Darwin

public protocol CredentialStoreProtocol: Sendable {
    func count(role: AIServiceRole) throws -> Int
    func removeAll(role: AIServiceRole) throws
    func write(_ data: Data, role: AIServiceRole, profileID: UUID, version: Int) throws
    func read(role: AIServiceRole, profileID: UUID, version: Int) throws -> Data
    func delete(role: AIServiceRole, profileID: UUID, version: Int) throws
    func deleteAll(role: AIServiceRole, profileID: UUID, keeping: Int?) throws
}

public actor SettingsStore {
    public nonisolated let fileURL: URL
    public nonisolated let credentials: (any CredentialStoreProtocol)?
    private let files = FileManager.default
    private var stopped = false
    private var current: AppSettingsDocument?

    public init(directory: URL = URL.applicationSupportDirectory.appending(path: "MacPowerToys"),
                credentials: (any CredentialStoreProtocol)? = nil) {
        fileURL = directory.appending(path: "settings.json")
        self.credentials = credentials
    }

    private func prepare(_ directory: URL) throws {
        try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    }

    private func replace(_ data: Data, at target: URL) throws {
        let temp = target.deletingLastPathComponent().appending(path: ".\(UUID()).tmp")
        let fd = open(temp.path, O_CREAT | O_WRONLY | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw SettingsError.storage }
        defer { close(fd) }
        do {
            guard fchmod(fd, 0o600) == 0 else { throw SettingsError.storage }
            try FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: data)
            guard fsync(fd) == 0, rename(temp.path, target.path) == 0 else { throw SettingsError.storage }
        } catch {
            unlink(temp.path)
            throw SettingsError.storage
        }
    }

    private func backupData(_ data: Data) throws -> Data {
        let sensitive: Set<String> = ["apikey", "key", "token", "accesstoken", "refreshtoken",
                                      "authorization", "password", "secret", "credential", "bearertoken"]
        var changed = false
        func sanitize(_ value: Any) -> Any {
            if let array = value as? [Any] { return array.map(sanitize) }
            guard let object = value as? [String: Any] else { return value }
            var result: [String: Any] = [:]
            for (key, child) in object {
                let field = key.lowercased().filter(\.isLetter)
                if sensitive.contains(field) || field.hasSuffix("apikey") {
                    changed = true
                    continue
                }
                result[key] = sanitize(child)
            }
            return result
        }
        let object = sanitize(try JSONSerialization.jsonObject(with: data))
        return changed ? try JSONSerialization.data(withJSONObject: object, options: .sortedKeys) : data
    }

    private func backup(_ data: Data, version: Int) throws -> URL {
        let root = fileURL.deletingLastPathComponent()
        let backups = root.appending(path: "backups")
        try prepare(backups)
        let stamp = Date.now.ISO8601Format(.init(includingFractionalSeconds: true))
        let directory = backups.appending(path: "v\(version)-to-v3-\(stamp)")
        try files.createDirectory(at: directory, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        let snapshot = root.appending(path: "pomodoro.json")
        if files.fileExists(atPath: snapshot.path) {
            try replace(Data(contentsOf: snapshot), at: directory.appending(path: snapshot.lastPathComponent))
        }
        try replace(backupData(data), at: directory.appending(path: fileURL.lastPathComponent))
        return directory
    }

    public func load() -> SettingsLoadState {
        struct Header: Decodable { let schemaVersion: Int }
        guard !stopped else { return .readOnlyCorrupted(reason: .readOnly, rawFileURL: fileURL) }
        current = nil
        do {
            try prepare(fileURL.deletingLastPathComponent())
            if !files.fileExists(atPath: fileURL.path) {
                let document = AppSettingsDocument()
                try commit(document)
                return .loaded(document)
            }
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            let version = try decoder.decode(Header.self, from: data).schemaVersion
            switch version {
            case 3:
                let document = try decoder.decode(AppSettingsDocument.self, from: data)
                try document.validate()
                try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
                current = document
                return .loaded(document)
            case 1, 2:
                let document = try AppSettingsDocument.migrate(data)
                let directory = try backup(data, version: version)
                try commit(document)
                return .migrated(document, backupDirectoryURL: directory)
            default:
                return .readOnlyUnsupportedSchema(version: version, rawFileURL: fileURL)
            }
        } catch {
            return .readOnlyCorrupted(reason: error as? SettingsError ?? (error is CocoaError ? .storage : .invalidDocument),
                                      rawFileURL: fileURL)
        }
    }

    private func commit(_ document: AppSettingsDocument) throws {
        try document.validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try replace(encoder.encode(document), at: fileURL)
        current = document
    }

    public func save(_ document: AppSettingsDocument) throws {
        guard let current else { throw SettingsError.readOnly }
        guard current.aiServices == document.aiServices else { throw SettingsError.invalidDocument }
        try commit(document)
    }

    @discardableResult public func upsertProfile(_ input: AIServiceProfile, role: AIServiceRole,
                                                newCredential: Data? = nil) throws -> AppSettingsDocument {
        guard var document = current, var config = document.aiServices[role] else { throw SettingsError.readOnly }
        let old = config.profiles.first { $0.id == input.id }
        guard newCredential?.isEmpty != true else { throw SettingsError.credentialUnavailable }
        let addressChanged = old?.baseURLString != input.baseURLString
        let profile = input.updated(from: old, replacingCredential: newCredential != nil)
        if let index = config.profiles.firstIndex(where: { $0.id == input.id }) {
            config.profiles[index] = profile
        } else { config.profiles.append(profile) }
        if config.activeProfileID == profile.id && !profile.canActivate { config.activeProfileID = nil }
        document.aiServices[role] = config
        try document.validate()
        let retiring = old?.hasStoredCredential == true && (addressChanged || newCredential != nil)
        if retiring || newCredential != nil {
            guard let credentials else { throw SettingsError.credentialUnavailable }
            if let newCredential {
                try credentials.write(newCredential, role: role, profileID: input.id, version: profile.credentialVersion)
            }
            do { try commit(document) } catch {
                if newCredential != nil {
                    do { try credentials.delete(role: role, profileID: input.id, version: profile.credentialVersion) }
                    catch { throw SettingsError.cleanupRequired }
                }
                throw error
            }
            if retiring { try retryCleanup(role: role, profileID: input.id) }
        } else { try commit(document) }
        return document
    }

    public func retryCleanup(role: AIServiceRole, profileID: UUID) throws {
        guard let current else { throw SettingsError.readOnly }
        guard let credentials else { throw SettingsError.credentialUnavailable }
        let profile = current.aiServices[role]?.profiles.first { $0.id == profileID }
        do {
            try credentials.deleteAll(role: role, profileID: profileID,
                                      keeping: profile?.hasStoredCredential == true ? profile?.credentialVersion : nil)
        } catch { throw SettingsError.cleanupRequired }
    }

    @discardableResult public func deleteProfile(role: AIServiceRole, profileID: UUID) throws -> AppSettingsDocument {
        guard var document = current, var config = document.aiServices[role] else { throw SettingsError.readOnly }
        guard credentials != nil else { throw SettingsError.credentialUnavailable }
        config.profiles.removeAll { $0.id == profileID }
        if config.activeProfileID == profileID { config.activeProfileID = nil }
        document.aiServices[role] = config
        try commit(document)
        try retryCleanup(role: role, profileID: profileID)
        return document
    }

    @discardableResult public func selectActiveProfile(role: AIServiceRole, profileID: UUID?) throws -> AppSettingsDocument {
        guard var document = current else { throw SettingsError.readOnly }
        document.aiServices[role]?.activeProfileID = profileID
        try commit(document)
        return document
    }

    func credentialCount() throws -> Int {
        if let current {
            return current.aiServices.values.flatMap(\.profiles).count(where: \.hasStoredCredential)
        }
        guard let credentials else { throw SettingsError.credentialUnavailable }
        return try AIServiceRole.allCases.reduce(0) { try $0 + credentials.count(role: $1) }
    }

    func stopWriting() {
        stopped = true
        current = nil
    }

    func removeCredentials() -> Int {
        guard stopped, let credentials else { return 0 }
        var failures = 0
        for role in AIServiceRole.allCases {
            do { try credentials.removeAll(role: role) }
            catch { failures += 1 }
        }
        return failures
    }
}
