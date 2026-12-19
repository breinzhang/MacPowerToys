import AppKit
import MacPowerToysCore

@main
@MainActor
final class MacPowerToysApp: NSObject, NSApplicationDelegate {
    private var status: StatusBarController?

    private var startup: Task<ShellModel, Never>?
    private var terminating = false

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
        if NSApp.activationPolicy() != .accessory { NSApp.setActivationPolicy(.accessory) }
        let menu = NSMenu()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenu.addItem(withTitle: "退出 MacPowerToys", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let item = NSMenuItem()
        menu.addItem(item)
        item.submenu = appMenu
        let edit = NSMenu(title: "编辑")
        edit.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        menu.addItem(withTitle: edit.title, action: nil, keyEquivalent: "").submenu = edit
        NSApp.mainMenu = menu
        let keys = CarbonHotkeyManager()
        startup = Task {
            let store = SettingsStore(credentials: KeychainCredentialStore())
            let model = await ShellModel.launch(store: store, manager: keys)
            if !terminating { status = StatusBarController(model: model, keys: keys) }
            return model
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let startup else { return .terminateNow }
        guard !terminating else { return .terminateLater }
        terminating = true
        let start = ContinuousClock.now
        var replied = false
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            guard !replied else { return }
            replied = true
            AppLogger(.lifecycle, .shutdown, .timeout, since: start).record()
            sender.reply(toApplicationShouldTerminate: true)
        }
        Task {
            await startup.value.terminate()
            guard !replied else { return }
            replied = true
            timeout.cancel()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        status?.shutdown()
    }
}
