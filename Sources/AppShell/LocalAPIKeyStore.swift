import Foundation
import MacPowerToysCore

struct LocalAPIKeyStore: CredentialStoreProtocol {
    let directory: URL

    init(root: URL = URL.applicationSupportDirectory.appending(path: "MacPowerToys")) {
        directory = root.appending(path: "APIKeys", directoryHint: .isDirectory)
    }

    private func checkDirectory() throws {
        if mkdir(directory.path, 0o700) != 0 && errno != EEXIST { throw SettingsError.storage }
        var info = stat()
        guard lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else { throw SettingsError.storage }
    }

    private func file(_ role: AIServiceRole, _ id: UUID, _ version: Int) -> URL {
        directory.appending(path: "\(role.rawValue).\(id.uuidString).v\(version)")
    }

    func write(_ data: Data, role: AIServiceRole, profileID: UUID, version: Int) throws {
        try checkDirectory()
        let url = file(role, profileID, version)
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW_ANY | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw SettingsError.storage }
        defer { close(fd) }
        do {
            try FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: data)
            guard fsync(fd) == 0 else { throw SettingsError.storage }
        } catch {
            unlink(url.path)
            throw SettingsError.storage
        }
    }

    func read(role: AIServiceRole, profileID: UUID, version: Int) throws -> Data {
        try checkDirectory()
        let fd = open(file(role, profileID, version).path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw SettingsError.credentialUnavailable }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_mode & 0o077 == 0, info.st_nlink == 1,
              let data = try FileHandle(fileDescriptor: fd, closeOnDealloc: false).readToEnd()
        else { throw SettingsError.credentialUnavailable }
        return data
    }

    private func entries(_ role: AIServiceRole) throws -> [URL] {
        try checkDirectory()
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix(role.rawValue + ".") }
    }

    func count(role: AIServiceRole) throws -> Int { try entries(role).count }

    func delete(role: AIServiceRole, profileID: UUID, version: Int) throws {
        try checkDirectory()
        if unlink(file(role, profileID, version).path) != 0 && errno != ENOENT { throw SettingsError.storage }
    }

    func deleteAll(role: AIServiceRole, profileID: UUID, keeping: Int?) throws {
        let prefix = "\(role.rawValue).\(profileID.uuidString).v"
        for url in try entries(role) where url.lastPathComponent.hasPrefix(prefix) {
            if let version = Int(url.lastPathComponent.dropFirst(prefix.count)), version != keeping {
                try delete(role: role, profileID: profileID, version: version)
            }
        }
    }

    func removeAll(role: AIServiceRole) throws {
        for url in try entries(role) where unlink(url.path) != 0 { throw SettingsError.storage }
    }
}
