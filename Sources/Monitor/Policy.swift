import AppKit
import MacPowerToysCore

struct Target: Equatable, Sendable {
    let identity: Identity
    let app: NSRunningApplication
    let bundleID, path, name, user: String
    let launched: Date

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.app == rhs.app && lhs.identity == rhs.identity && lhs.bundleID == rhs.bundleID
            && lhs.path == rhs.path && lhs.name == rhs.name && lhs.user == rhs.user && lhs.launched == rhs.launched
    }
}

enum ProcessTerminationPolicy {
    struct Restriction: Error { let message: String }
    static let protected = Set(["finder", "dock", "systemuiserver", "windowserver", "loginwindow", "launchd"])

    static func inspect(_ pid: pid_t) throws(Restriction) -> Target {
        guard let identity = Identity.read(pid) else { throw Restriction(message: "身份未知") }
        return try evaluate(identity.key)
    }

    static func evaluate(_ key: ProcessKey, retained: NSRunningApplication? = nil) throws(Restriction) -> Target {
        guard let id = Identity.read(key.pid), id.key == key else { throw Restriction(message: "进程身份已变化") }
        guard key.pid != getpid(), key.pid > 1, getuid() != 0, getuid() == geteuid(),
              key.uid == geteuid(), id.realUID == getuid() else { throw Restriction(message: "自身或用户受限") }
        guard let current = NSRunningApplication(processIdentifier: key.pid) else {
            throw Restriction(message: "非应用进程")
        }
        // AppKit 每次查询可返回不同包装对象，复核后始终使用最初保留的对象。
        let app = retained ?? current
        guard current == app, current.launchDate == app.launchDate, current.bundleIdentifier == app.bundleIdentifier,
              current.activationPolicy == .regular, !current.isTerminated, app.activationPolicy == .regular,
              !app.isTerminated, app.isFinishedLaunching, let launched = app.launchDate,
              let bundleID = app.bundleIdentifier, !bundleID.isEmpty,
              let name = app.localizedName, !name.isEmpty,
              let user = accountName(key.uid) else { throw Restriction(message: "非可验证的前台应用") }
        guard let url = app.bundleURL?.resolvingSymlinksInPath(), url.isFileURL, url.pathExtension == "app",
              let bundle = Bundle(url: url), bundle.bundleIdentifier == bundleID,
              let exe = bundle.executableURL?.resolvingSymlinksInPath(), exe.isFileURL,
              exe.path.hasPrefix(url.path + "/Contents/MacOS/"),
              (try? exe.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true,
              app.executableURL?.resolvingSymlinksInPath().path == exe.path,
              let path = Identity.path(key.pid), URL(fileURLWithPath: path).resolvingSymlinksInPath().path == exe.path
        else { throw Restriction(message: "无法验证本地应用主程序") }
        let identifier = bundleID.lowercased()
        guard !["/system/", "/usr/", "/bin/", "/sbin/"].contains(where: exe.path.lowercased().hasPrefix),
              ![name, id.name, exe.lastPathComponent].contains(where: { protected.contains($0.lowercased()) }),
              !protected.contains(where: { identifier == "com.apple." + $0 }),
              !identifier.hasPrefix(AppIdentity.bundleIdentifier.lowercased()),
              !url.path.contains(".app/Contents/"),
              bundle.object(forInfoDictionaryKey: "LSUIElement") as? Bool != true,
              bundle.object(forInfoDictionaryKey: "LSBackgroundOnly") as? Bool != true
        else { throw Restriction(message: "受保护的应用或组件") }
        var parent = id.parent
        var seen: Set<pid_t> = []
        while parent != 1 {
            guard parent > 1, parent != getpid(), seen.insert(parent).inserted,
                  let ancestor = Identity.read(parent) else { throw Restriction(message: "自身组件或父进程未知") }
            parent = ancestor.parent
        }
        guard Identity.read(key.pid) == id, !app.isTerminated else { throw Restriction(message: "无法复核实例") }
        return Target(identity: id, app: app, bundleID: bundleID, path: exe.path, name: name, user: user, launched: launched)
    }
}

func accountName(_ uid: uid_t) -> String? {
    var record = passwd()
    var result: UnsafeMutablePointer<passwd>?
    var buffer = [CChar](repeating: 0, count: 16384)
    return buffer.withUnsafeMutableBufferPointer {
        guard getpwuid_r(uid, &record, $0.baseAddress!, $0.count, &result) == 0,
              result != nil, let name = record.pw_name else { return nil }
        return String(validatingCString: name)
    }
}
