import AppKit
import MacPowerToysCore

@main
@MainActor
final class MacPowerToysApp: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?

    static func main() {
        if CommandLine.arguments.contains("--self-check") {
            let process = ProcessInfo.processInfo
            let bundle = Bundle.main
            guard let identifier = bundle.bundleIdentifier,
                  let minimum = bundle.object(forInfoDictionaryKey: "LSMinimumSystemVersion") as? String,
                  identifier == AppIdentity.bundleIdentifier,
                  minimum == AppIdentity.minimumSystemVersion else {
                exit(EXIT_FAILURE)
            }
            print("arch=\(AppIdentity.architecture) bundle=\(identifier) pid=\(process.processIdentifier)")
            print("macOS=\(process.operatingSystemVersionString) minos=\(minimum)")
            return
        }

        let delegate = MacPowerToysApp()
        let application = NSApplication.shared
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.title = "MacPowerToys"
        let menu = NSMenu()
        menu.addItem(withTitle: "退出 MacPowerToys", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        statusItem = item
    }
}
