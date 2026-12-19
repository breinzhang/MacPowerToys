import Foundation
import MacPowerToysCore

public enum ProcessID: Hashable, Sendable {
    case stable(ProcessKey)
    case temporary(UUID, pid_t)

    public var pid: pid_t {
        switch self {
        case .stable(let key): key.pid
        case .temporary(_, let pid): pid
        }
    }
}

public struct ProcessRow: Identifiable, Sendable {
    public let id: ProcessID
    public let name, user: String
    public let path: String?
    public let cpu, memory: Reading
    public let gpu = Reading.processGPU
    public let restriction: String?
    let target: Target?
    public var pid: pid_t { id.pid }
}

public struct SystemSample: Sendable {
    public let instant: ContinuousClock.Instant
    public let timestamp: Date
    public let cpu, memory, gpu: Reading
    public let totalMemory: UInt64
    public let discontinuity: Bool
}

public struct MonitorSnapshot: Sendable {
    public let system: SystemSample
    public let interval: Duration?
    public let rows: [ProcessRow]
    public let history: [SystemSample]
    public let enumerated: Bool
    public var coverage: Int { rows.filter { $0.gpu.number != nil }.count }
    public var topProcesses: [ProcessRow] {
        Array(rows.filter { $0.cpu.number != nil }.sorted(by: ProcessSort().precedes).prefix(10))
    }
}

private struct TrendBuffer {
    private let origin = ContinuousClock.now
    private var slots = [SystemSample?](repeating: nil, count: 61)
    private(set) var last: SystemSample?

    mutating func append(_ sample: SystemSample) -> [SystemSample] {
        let index = Int((sample.instant - origin).components.seconds) % slots.count
        slots[index] = sample
        last = sample
        return (1...slots.count).compactMap { offset in
            guard let point = slots[(index + offset) % slots.count],
                  sample.instant - point.instant <= .seconds(60) else { return nil }
            return point
        }
    }
}

public actor MonitorSampler {
    private var inFlight: UUID?
    private var counters: HostCounters?
    private var previous: [ProcessKey: Usage] = [:]
    private var history = TrendBuffer()
    private var users: [uid_t: String] = [:]
    private var lastPeriod: Duration = .seconds(5)

    public init() {}

    func reset() {
        inFlight = nil
        counters = nil
        previous.removeAll()
        history = TrendBuffer()
        users.removeAll()
    }

    func sample(expanded: Bool, selected: ProcessKey?, lifecycle: LifecycleCoordinator,
                token: OperationToken) async -> MonitorSnapshot? {
        guard !Task.isCancelled, inFlight == nil, token.module == .monitor else { return nil }
        let sampleID = UUID()
        inFlight = sampleID
        defer { if inFlight == sampleID { inFlight = nil } }
        let now = ContinuousClock.now
        let interval = history.last.map { now - $0.instant }
        let gap = interval.map { $0 > lastPeriod * 1.5 } ?? true
        var accounts = users
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let total = ProcessInfo.processInfo.physicalMemory
        let current = HostCounters.read(host)
        let system = SystemSample(instant: now, timestamp: Date(),
                                  cpu: current?.cpu(after: gap ? nil : counters) ?? .unavailable(.failed),
                                  memory: HostCounters.memory(host, total: total), gpu: HostCounters.gpu(),
                                  totalMemory: total, discontinuity: gap)
        let pids = expanded ? Identity.allPIDs() : selected.map { [$0.pid] } ?? []
        var next: [ProcessKey: Usage] = [:]
        var rows: [ProcessRow] = []
        for pid in pids ?? [] {
            if Task.isCancelled { return nil }
            errno = 0
            let identity = Identity.read(pid)
            let identityError: MissingReason = errno == EACCES || errno == EPERM ? .permission : .failed
            let path = Identity.path(pid)
            errno = 0
            let usage = Usage.read(pid)
            let reason: MissingReason = errno == EACCES || errno == EPERM ? .permission : .failed
            guard let identity, identity == Identity.read(pid) else {
                if expanded {
                    let missing: MissingReason = identity == nil ? identityError : .failed
                    rows.append(ProcessRow(id: .temporary(sampleID, pid), name: "PID \(pid)", user: "未知",
                                           path: nil, cpu: .unavailable(missing), memory: .unavailable(missing),
                                           restriction: "身份未知", target: nil))
                }
                continue
            }
            let key = identity.key
            guard expanded || key == selected else { continue }
            next[key] = usage
            if accounts[key.uid] == nil { accounts[key.uid] = accountName(key.uid) ?? "UID \(key.uid)" }
            var target: Target?
            var restriction: String?
            do { target = try ProcessTerminationPolicy.evaluate(key) }
            catch { restriction = error.message }
            let fallback = path.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "PID \(pid)"
            rows.append(ProcessRow(id: .stable(key), name: target?.name ?? (identity.name.isEmpty ? fallback : identity.name),
                                   user: accounts[key.uid]!, path: target?.path ?? path,
                                   cpu: usage?.cpu(after: gap ? nil : previous[key]) ?? .unavailable(reason),
                                   memory: usage.map { .value(Double($0.bytes), unit: "B", source: "ri_phys_footprint") }
                                       ?? .unavailable(reason), restriction: restriction, target: target))
        }
        guard await lifecycle.validateCommit(token: token), inFlight == sampleID, !Task.isCancelled else { return nil }
        lastPeriod = .seconds(expanded ? 1 : 5)
        counters = current
        let points = history.append(system)
        users = accounts
        previous = next
        return MonitorSnapshot(system: system, interval: interval, rows: rows, history: points,
                               enumerated: expanded && pids != nil)
    }
}

struct ProcessSort: SortComparator {
    enum Column { case name, pid, user, cpu, memory, gpu }
    var column: Column = .cpu
    var order: SortOrder = .reverse

    func precedes(_ a: ProcessRow, _ b: ProcessRow) -> Bool { compare(a, b) == .orderedAscending }

    func compare(_ a: ProcessRow, _ b: ProcessRow) -> ComparisonResult {
        func compareValues<T: Comparable>(_ x: T?, _ y: T?) -> ComparisonResult {
            if let x, let y, x != y { return (x < y) == (order == .forward) ? .orderedAscending : .orderedDescending }
            if (x == nil) != (y == nil) { return x == nil ? .orderedDescending : .orderedAscending }
            return a.pid == b.pid ? .orderedSame : a.pid < b.pid ? .orderedAscending : .orderedDescending
        }
        switch column {
        case .name: return compareValues(a.name, b.name)
        case .pid: return compareValues(a.pid, b.pid)
        case .user: return compareValues(a.user == "未知" ? nil : a.user, b.user == "未知" ? nil : b.user)
        case .cpu: return compareValues(a.cpu.number, b.cpu.number)
        case .memory: return compareValues(a.memory.number, b.memory.number)
        case .gpu: return compareValues(a.gpu.number, b.gpu.number)
        }
    }
}
