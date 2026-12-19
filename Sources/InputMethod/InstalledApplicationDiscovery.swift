import AppKit
import UniformTypeIdentifiers

struct InstalledApplication: Identifiable {
    let id: String
    let name: String
    let icon: NSImage
}

@MainActor
enum InstalledApplicationDiscovery {
    static func application(at url: URL) -> InstalledApplication? {
        guard url.pathExtension.lowercased() == "app", let bundle = Bundle(url: url),
              let id = bundle.bundleIdentifier, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? url.deletingPathExtension().lastPathComponent
        return InstalledApplication(id: id, name: name, icon: NSWorkspace.shared.icon(forFile: url.path))
    }

    static func running() -> [InstalledApplication] {
        var seen = Set<String>()
        return NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, let url = app.bundleURL,
                  let item = application(at: url), seen.insert(item.id).inserted else { return nil }
            return item
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func choose() async throws -> InstalledApplication? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard await panel.begin() == .OK, let url = panel.url else { return nil }
        guard let item = application(at: url) else { throw InputMethodRuleError.invalidBundleID }
        return item
    }
}
