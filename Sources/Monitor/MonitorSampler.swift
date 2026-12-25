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
    public let estimatedGPU: Reading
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
    public let topProcesses: [ProcessRow]
    func summary(sortedBy sort: ProcessSort?) -> [ProcessRow] {
        guard let sort, enumerated else { return topProcesses }
        let candidates = rows.filter { row in
            switch sort.column {
            case .cpu: row.cpu.number != nil
            case .memory: row.memory.number != nil
            default: true
            }
        }
        return Array(candidates.sorted(by: sort.precedes).prefix(10))
    }

    public var coverage: Int { rows.count { $0.estimatedGPU.number != nil } }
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
    private var gpuCounters: [ProcessKey: ProcessGPUCounters] = [:]
    private var history = TrendBuffer()
    private var users: [uid_t: String] = [:]
    private var lastPeriod: Duration = .seconds(5)

    public init() {}

    private func user(_ uid: uid_t) -> String {
        if let cached = users[uid] { return cached }
        let name = accountName(uid) ?? "UID \(uid)"
        users[uid] = name
        return name
    }

    func reset() {
        inFlight = nil
        counters = nil
        previous.removeAll()
        gpuCounters.removeAll()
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
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let total = ProcessInfo.processInfo.physicalMemory
        let current = HostCounters.read(host)
        let system = SystemSample(instant: now, timestamp: Date(),
                                  cpu: current?.cpu(after: gap ? nil : counters) ?? .unavailable(.failed),
                                  memory: HostCounters.memory(host, total: total), gpu: HostCounters.gpu(),
                                  totalMemory: total, discontinuity: gap)
        let pids = Identity.allPIDs()
        let gpu = expanded ? ProcessGPUCounters.read() : [:]
        var nextGPUCounters: [ProcessKey: ProcessGPUCounters] = [:]
        var next: [ProcessKey: Usage] = [:]
        var rows: [ProcessRow] = []
        for pid in pids ?? [] {
            if Task.isCancelled { return nil }
            errno = 0
            guard let identity = Identity.read(pid) else {
                let reason: MissingReason = errno == EACCES || errno == EPERM ? .permission : .failed
                guard expanded, let summary = Identity.summary(pid) else { continue }
                let path = Identity.path(pid)
                let name = path.map { URL(fileURLWithPath: $0).lastPathComponent } ?? summary.name
                rows.append(ProcessRow(id: .temporary(sampleID, pid), name: name, user: user(summary.uid),
                                       path: path, cpu: .unavailable(reason), memory: .unavailable(reason),
                                       estimatedGPU: .unavailable(reason), restriction: "仅可读取基本进程信息", target: nil))
                continue
            }
            let key = identity.key
            let detailed = expanded || key == selected
            let path = Identity.path(pid)
            errno = 0
            let usage = Usage.read(pid)
            let reason: MissingReason = errno == EACCES || errno == EPERM ? .permission : .failed
            guard identity == Identity.read(pid) else { continue }
            next[key] = usage
            let cpu = usage?.cpu(after: gap ? nil : previous[key]) ?? .unavailable(reason)
            let memory = usage.map { Reading.value(Double($0.bytes), unit: "B", source: "ri_phys_footprint") }
                ?? .unavailable(reason)
            guard detailed || usage != nil else { continue }
            let currentGPU = gpu[pid]
            nextGPUCounters[key] = currentGPU
            let estimate = currentGPU?.estimate(after: gap ? nil : gpuCounters[key], interval: interval)
                ?? .unavailable(.unsupported("驱动未提供该进程的 GPU 时间"))
            var target: Target?
            var restriction: String?
            if detailed {
                do { target = try ProcessTerminationPolicy.evaluate(key) }
                catch { restriction = error.message }
            }
            let fallback = path.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "PID \(pid)"
            rows.append(ProcessRow(id: .stable(key), name: target?.name ?? (identity.name.isEmpty ? fallback : identity.name),
                                   user: user(key.uid), path: target?.path ?? path, cpu: cpu, memory: memory,
                                   estimatedGPU: estimate, restriction: restriction, target: target))
        }
        let measured = rows.filter { $0.cpu.number != nil }
        let top = measured.isEmpty
            ? rows.filter { $0.memory.number != nil }.sorted(by: ProcessSort(column: .memory).precedes).prefix(10)
            : measured.sorted(by: ProcessSort().precedes).prefix(10)
        if !expanded {
            rows = selected.map { key in rows.filter { $0.id == .stable(key) } } ?? []
        }
        guard await lifecycle.validateCommit(token: token), inFlight == sampleID, !Task.isCancelled else { return nil }
        lastPeriod = .seconds(expanded ? 1 : 5)
        counters = current
        let points = history.append(system)
        previous = next
        gpuCounters = nextGPUCounters
        return MonitorSnapshot(system: system, interval: interval, rows: rows, history: points,
                               enumerated: expanded && pids != nil, topProcesses: Array(top))
    }
}

struct ProcessSort: SortComparator {
    enum Column { case name, pid, user, cpu, memory, gpu }
    var column: Column = .cpu
    var order: SortOrder = .reverse

    func precedes(_ a: ProcessRow, _ b: ProcessRow) -> Bool { compare(a, b) == .orderedAscending }

    func compare(_ a: ProcessRow, _ b: ProcessRow) -> ComparisonResult {
        func byPID() -> ComparisonResult {
            a.pid == b.pid ? .orderedSame : a.pid < b.pid ? .orderedAscending : .orderedDescending
        }
        func compareValues<T: Comparable>(_ x: T?, _ y: T?) -> ComparisonResult {
            if let x, let y, x != y { return (x < y) == (order == .forward) ? .orderedAscending : .orderedDescending }
            if (x == nil) != (y == nil) { return x == nil ? .orderedDescending : .orderedAscending }
            return byPID()
        }
        switch column {
        case .name:
            let result = a.name.localizedStandardCompare(b.name)
            if result == .orderedSame { return byPID() }
            if order == .forward { return result }
            return result == .orderedAscending ? .orderedDescending : .orderedAscending
        case .pid: return compareValues(a.pid, b.pid)
        case .user: return compareValues(a.user, b.user)
        case .cpu: return compareValues(a.cpu.number, b.cpu.number)
        case .memory: return compareValues(a.memory.number, b.memory.number)
        case .gpu: return compareValues(a.estimatedGPU.number, b.estimatedGPU.number)
        }
    }
}
