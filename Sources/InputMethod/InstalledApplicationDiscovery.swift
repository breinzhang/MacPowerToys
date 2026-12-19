import AppKit
import UniformTypeIdentifiers

struct InstalledApplication: Identifiable {
    let id: String
    let name: String
    let icon: NSImage
}

@MainActor
enum InstalledApplicationDiscovery {
    static func application(at url: URL) throws -> InstalledApplication {
        guard url.pathExtension.lowercased() == "app", let bundle = Bundle(url: url),
              let id = bundle.bundleIdentifier else { throw InputMethodRuleError.invalidBundleID }
        try validateApplicationID(id)
        let name = ["CFBundleDisplayName", "CFBundleName"].lazy.compactMap { key in
            (bundle.object(forInfoDictionaryKey: key) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        }.first { !$0.isEmpty } ?? url.deletingPathExtension().lastPathComponent
        return InstalledApplication(id: id, name: name, icon: NSWorkspace.shared.icon(forFile: url.path))
    }

    static func running() -> [InstalledApplication] {
        var seen = Set<String>()
        return NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, let url = app.bundleURL,
                  let item = try? application(at: url), seen.insert(item.id).inserted else { return nil }
            return item
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func choose() async throws -> InstalledApplication? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard await panel.begin() == .OK, let url = panel.url else { return nil }
        return try application(at: url)
    }
}
