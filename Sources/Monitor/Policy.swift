import AppKit
import MacPowerToysCore

struct Target: Equatable, Sendable {
    let identity: Identity
    let app: NSRunningApplication?
    let bundleID: String?
    let path, name, user: String
    let launched: Date?

    func terminate(force: Bool) -> Bool {
        if let app { return force ? app.forceTerminate() : app.terminate() }
        // 用内核返回的审计令牌绑定进程实例，避免 PID 重用时误发信号。
        var task = mach_port_t()
        guard task_name_for_pid(mach_task_self_, identity.key.pid, &task) == KERN_SUCCESS else { return false }
        defer { mach_port_deallocate(mach_task_self_, task) }
        var token = audit_token_t()
        let size = MemoryLayout<audit_token_t>.size / MemoryLayout<integer_t>.size
        var count = mach_msg_type_number_t(size)
        let result = withUnsafeMutablePointer(to: &token) {
            $0.withMemoryRebound(to: integer_t.self, capacity: size) {
                task_info(task, task_flavor_t(TASK_AUDIT_TOKEN), $0, &count)
            }
        }
        guard result == KERN_SUCCESS, count == size, Identity.read(identity.key.pid) == identity,
              Identity.path(identity.key.pid) == path else { return false }
        return proc_signal_with_audittoken(&token, force ? SIGKILL : SIGTERM) == 0
    }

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
        guard let path = Identity.path(key.pid), path.hasPrefix("/"),
              let user = accountName(key.uid) else { throw Restriction(message: "无法验证进程路径或用户") }
        let executable = URL(fileURLWithPath: path)
        guard ![id.name, executable.lastPathComponent].contains(where: { protected.contains($0.lowercased()) }),
              !path.contains("/MacPowerToys.app/"),
              !path.hasPrefix("/System/") || path.hasPrefix("/System/Applications/"),
              !["/usr/libexec/", "/usr/sbin/", "/sbin/", "/Library/Apple/"].contains(where: path.hasPrefix)
        else { throw Restriction(message: "受保护的系统进程或自身组件") }
        var parent = id.parent
        var seen: Set<pid_t> = []
        while parent != 1 {
            guard parent > 1, parent != getpid(), seen.insert(parent).inserted,
                  let ancestor = Identity.read(parent) else { throw Restriction(message: "自身组件或父进程未知") }
            parent = ancestor.parent
        }
        let running = NSRunningApplication(processIdentifier: key.pid)
        guard let current = running, current.activationPolicy == .regular else {
            guard retained == nil, !path.hasPrefix("/System/"),
                  Identity.read(key.pid) == id else { throw Restriction(message: "受保护的组件或身份已变化") }
            return Target(identity: id, app: nil, bundleID: nil, path: path,
                          name: id.name.isEmpty ? executable.lastPathComponent : id.name, user: user, launched: nil)
        }
        // AppKit 每次查询可返回不同包装对象，复核后始终使用最初保留的对象。
        let app = retained ?? current
        guard current == app, current.launchDate == app.launchDate, current.bundleIdentifier == app.bundleIdentifier,
              current.activationPolicy == .regular, !current.isTerminated, app.activationPolicy == .regular,
              !app.isTerminated, app.isFinishedLaunching, let launched = app.launchDate,
              let bundleID = app.bundleIdentifier, !bundleID.isEmpty,
              let name = app.localizedName, !name.isEmpty else { throw Restriction(message: "非可验证的前台应用") }
        guard let url = app.bundleURL?.resolvingSymlinksInPath(), url.isFileURL, url.pathExtension == "app",
              let bundle = Bundle(url: url), bundle.bundleIdentifier == bundleID,
              let exe = bundle.executableURL?.resolvingSymlinksInPath(), exe.isFileURL,
              exe.path.hasPrefix(url.path + "/Contents/MacOS/"),
              (try? exe.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true,
              app.executableURL?.resolvingSymlinksInPath().path == exe.path
        else { throw Restriction(message: "无法验证本地应用主程序") }
        let cloneSuffix = "/\(url.lastPathComponent).bundle/Contents/MacOS/\(exe.lastPathComponent)"
        let isSigningClone = path.hasPrefix("/private/var/folders/")
            && path.contains("/X/\(bundleID).code_sign_clone/code_sign_clone.") && path.hasSuffix(cloneSuffix)
        guard executable.resolvingSymlinksInPath().path == exe.path || isSigningClone else {
            throw Restriction(message: "进程路径与应用不匹配")
        }
        let identifier = bundleID.lowercased()
        guard !protected.contains(name.lowercased()),
              !protected.contains(where: { identifier == "com.apple." + $0 }),
              !identifier.hasPrefix(AppIdentity.bundleIdentifier.lowercased()),
              !url.path.contains(".app/Contents/"),
              bundle.object(forInfoDictionaryKey: "LSUIElement") as? Bool != true,
              bundle.object(forInfoDictionaryKey: "LSBackgroundOnly") as? Bool != true
        else { throw Restriction(message: "受保护的应用或组件") }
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
