import AppKit
import MacPowerToysCore

@main
@MainActor
final class MacPowerToysApp: NSObject, NSApplicationDelegate {
    private var status: StatusBarController?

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
        NSApp.setActivationPolicy(.accessory)
        let menu = NSMenu()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenu.addItem(withTitle: "退出 MacPowerToys", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let item = NSMenuItem()
        menu.addItem(item)
        item.submenu = appMenu
        NSApp.mainMenu = menu
        let keys = CarbonHotkeyManager()
        status = StatusBarController(model: ShellModel(state: AppShellState(), manager: keys), keys: keys)
    }

    func applicationWillTerminate(_ notification: Notification) {
        status?.shutdown()
    }
}
