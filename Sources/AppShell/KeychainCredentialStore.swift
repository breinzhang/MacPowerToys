import Foundation
import Security
import LocalAuthentication
import MacPowerToysCore

struct KeychainCredentialStore: CredentialStoreProtocol {
    struct Failure: Error, Equatable { let status: OSStatus }
    let servicePrefix: String

    init(servicePrefix: String = AppIdentity.bundleIdentifier) {
        self.servicePrefix = servicePrefix
    }

    private func query(_ role: AIServiceRole) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "\(servicePrefix).\(role.rawValue)",
         kSecAttrSynchronizable as String: kCFBooleanFalse as Any]
    }

    private func item(_ role: AIServiceRole, _ id: UUID, _ version: Int) -> [String: Any] {
        var attributes = query(role)
        attributes[kSecAttrAccount as String] = "\(id.uuidString).v\(version)"
        return attributes
    }

    private func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    func write(_ data: Data, role: AIServiceRole, profileID: UUID, version: Int) throws {
        let match = item(role, profileID, version)
        let value = [kSecValueData as String: data]
        let status = SecItemAdd(match.merging(value) { _, new in new } as CFDictionary, nil)
        if status == errSecDuplicateItem {
            try check(SecItemUpdate(match as CFDictionary, value as CFDictionary))
        } else { try check(status) }
    }

    func read(role: AIServiceRole, profileID: UUID, version: Int) throws -> Data {
        var match = item(role, profileID, version)
        match[kSecReturnData as String] = true
        var result: CFTypeRef?
        try check(SecItemCopyMatching(match as CFDictionary, &result))
        guard let data = result as? Data else { throw Failure(status: errSecDecode) }
        return data
    }

    func delete(role: AIServiceRole, profileID: UUID, version: Int) throws {
        let status = SecItemDelete(item(role, profileID, version) as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    func deleteAll(role: AIServiceRole, profileID: UUID, keeping: Int?) throws {
        let rows = try attributes(role)
        let prefix = profileID.uuidString + ".v"
        for row in rows {
            guard let account = row[kSecAttrAccount as String] as? String, account.hasPrefix(prefix),
                  let version = Int(account.dropFirst(prefix.count)), version != keeping else { continue }
            try delete(role: role, profileID: profileID, version: version)
        }
    }

    func count(role: AIServiceRole) throws -> Int {
        try attributes(role).count
    }

    func removeAll(role: AIServiceRole) throws {
        for row in try attributes(role) {
            guard let account = row[kSecAttrAccount as String] as? String else { continue }
            var match = query(role)
            match[kSecAttrAccount as String] = account
            SecItemDelete(match as CFDictionary)
        }
        guard try count(role: role) == 0 else { throw SettingsError.cleanupRequired }
    }

    private func attributes(_ role: AIServiceRole) throws -> [[String: Any]] {
        var match = query(role)
        let context = LAContext()
        context.interactionNotAllowed = true
        match[kSecUseAuthenticationContext as String] = context
        match[kSecMatchLimit as String] = kSecMatchLimitAll
        match[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(match as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        try check(status)
        guard let rows = result as? [[String: Any]] else { throw Failure(status: errSecDecode) }
        return rows
    }
}
