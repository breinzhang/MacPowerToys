import AppKit
import AVFoundation
import ApplicationServices
import LocalAuthentication
import MacPowerToysCore
import Security
import UserNotifications

actor SystemPermissionsAdapter: PermissionProviderProtocol {
    private(set) var bookmarks: [PermissionKind: Data]
    private let credentialServices: [String]

    init(bookmarks: [PermissionKind: Data] = [:], credentialServices: [String] = []) {
        self.bookmarks = bookmarks
        self.credentialServices = credentialServices
    }

    func refreshSnapshot() async -> PermissionSnapshot {
        var statuses: [PermissionKind: PermissionStatus] = [:]
        for kind in PermissionKind.allCases { statuses[kind] = await status(kind) }
        return PermissionSnapshot(statuses: statuses)
    }

    private var bundled: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    private func status(_ kind: PermissionKind) async -> PermissionStatus {
        switch kind {
        case .accessibility:
            return AXIsProcessTrusted() ? .granted : .denied
        case .screenRecording:
            return CGPreflightScreenCaptureAccess() ? .granted : .denied
        case .microphone:
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: return .granted
            case .denied: return .denied
            case .restricted: return .restricted
            case .notDetermined: return .notDetermined
            @unknown default: return .unavailable("未知麦克风状态")
            }
        case .notifications:
            guard bundled else { return .unavailable("需要应用程序包") }
            switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
            case .authorized, .provisional, .ephemeral: return .granted
            case .denied: return .denied
            case .notDetermined: return .notDetermined
            @unknown default: return .unavailable("未知通知状态")
            }
        case .audioDirectory, .textDirectory:
            guard let data = bookmarks[kind] else { return .notDetermined }
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI, .withoutMounting],
                                     relativeTo: nil, bookmarkDataIsStale: &stale), !stale else {
                return .unavailable("目录书签已失效")
            }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
                  FileManager.default.isWritableFile(atPath: url.path) else { return .denied }
            return .granted
        case .keychain:
            let results = credentialMetadata().values
            if results.contains(.denied) { return .denied }
            if results.isEmpty || results.contains(.missing) { return .notDetermined }
            if results.contains(.unavailable) { return .unavailable("无法检查钥匙串") }
            return .unavailable("仅确认凭证元数据存在，尚未验证密钥能否读取")
        }
    }

    enum CredentialMetadataStatus: Sendable {
        case present, missing, denied, unavailable
    }

    func credentialMetadata() -> [String: CredentialMetadataStatus] {
        let context = LAContext()
        context.interactionNotAllowed = true
        var results: [String: CredentialMetadataStatus] = [:]
        for service in credentialServices {
            let query: [CFString: Any] = [
                kSecClass: kSecClassGenericPassword, kSecAttrService: service,
                kSecUseAuthenticationContext: context, kSecReturnAttributes: true
            ]
            results[service] = switch SecItemCopyMatching(query as CFDictionary, nil) {
            case errSecSuccess: .present
            case errSecItemNotFound: .missing
            case errSecInteractionNotAllowed, errSecAuthFailed: .denied
            default: .unavailable
            }
        }
        return results
    }

    func requestPermission(_ kind: PermissionKind) async -> PermissionStatus {
        switch kind {
        case .accessibility:
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        case .screenRecording:
            _ = CGRequestScreenCaptureAccess()
        case .microphone:
            guard bundled, let description = Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription")
                as? String, !description.isEmpty else { return .unavailable("缺少麦克风用途说明") }
            _ = await AVCaptureDevice.requestAccess(for: .audio)
        case .notifications:
            guard bundled else { return .unavailable("需要应用程序包") }
            do { _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
            catch { return .unavailable("无法请求通知权限") }
        case .audioDirectory, .textDirectory:
            if let url = await Self.selectDirectory() {
                do {
                    bookmarks[kind] = try url.bookmarkData(options: .withSecurityScope)
                } catch { return .unavailable("无法保存目录书签") }
            }
        case .keychain:
            break
        }
        return await status(kind)
    }

    @MainActor private static func selectDirectory() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        return panel.runModal() == .OK ? panel.url : nil
    }
}
