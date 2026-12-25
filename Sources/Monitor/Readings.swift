import Foundation
import IOKit

public enum MissingReason: Equatable, Sendable {
    case firstSample, permission, unsupported(String), stale, failed

    public var message: String {
        switch self {
        case .firstSample: "等待下一次采样"
        case .permission: "无读取权限"
        case .unsupported(let reason): reason
        case .stale: "数据已过期"
        case .failed: "读取失败"
        }
    }
}

public enum Reading: Equatable, Sendable {
    case value(Double, unit: String, source: String)
    case unavailable(MissingReason)

    public var number: Double? {
        if case .value(let value, _, _) = self { return value }
        return nil
    }

    public var display: String {
        switch self {
        case .unavailable(let reason): return reason.message
        case .value(let n, let unit, _):
            if unit == "B" {
                return n >= 1073741824 ? String(format: "%.2f GiB", n / 1073741824)
                    : String(format: "%.1f MiB", n / 1048576)
            }
            return String(format: "%.1f%@", n, unit)
        }
    }
}

public struct ProcessKey: Hashable, Sendable {
    public let pid: pid_t
    public let startSec, startUsec: UInt64
    public let uid: uid_t
}

struct Identity: Equatable {
    let key: ProcessKey
    let realUID: uid_t
    let parent: pid_t
    let name: String

    static func read(_ pid: pid_t) -> Self? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_pid == pid, info.pbi_start_tvsec > 0, info.pbi_start_tvusec < 1000000 else { return nil }
        let key = ProcessKey(pid: pid, startSec: info.pbi_start_tvsec,
                             startUsec: info.pbi_start_tvusec, uid: info.pbi_uid)
        let name = withUnsafeBytes(of: info.pbi_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return Self(key: key, realUID: info.pbi_ruid, parent: pid_t(info.pbi_ppid), name: name)
    }

    static func summary(_ pid: pid_t) -> (name: String, uid: uid_t)? {
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size,
              info.pbsi_pid == pid else { return nil }
        let name = withUnsafeBytes(of: info.pbsi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return name.isEmpty ? nil : (name, info.pbsi_uid)
    }

    static func path(_ pid: pid_t) -> String? {
        var bytes = [UInt8](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &bytes, UInt32(bytes.count))
        guard length > 0 else { return nil }
        return String(bytes: bytes.prefix(Int(length)), encoding: .utf8)
    }

    static func allPIDs() -> [pid_t]? {
        let count = proc_listallpids(nil, 0)
        guard count > 0, count < 1_000_000 else { return nil }
        var pids = [pid_t](repeating: 0, count: Int(count) + 128)
        let read = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        guard read > 0, read < pids.count else { return nil }
        return pids.prefix(Int(read)).filter { $0 > 0 }
    }
}

extension Duration {
    var secondsValue: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}

struct Usage {
    let ticks, bytes: UInt64
    let time: ContinuousClock.Instant

    static func read(_ pid: pid_t) -> Self? {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        let (ticks, overflow) = info.ri_user_time.addingReportingOverflow(info.ri_system_time)
        guard status == 0, !overflow else { return nil }
        return Self(ticks: ticks, bytes: info.ri_phys_footprint, time: .now)
    }

    static let timebase: mach_timebase_info_data_t = {
        var scale = mach_timebase_info_data_t()
        mach_timebase_info(&scale)
        return scale
    }()

    func cpu(after previous: Self?) -> Reading {
        guard let previous, ticks >= previous.ticks else { return .unavailable(.firstSample) }
        let elapsed = (time - previous.time).secondsValue
        let scale = Self.timebase
        guard elapsed > 0, scale.denom > 0, scale.numer > 0 else { return .unavailable(.failed) }
        let ns = Double(ticks - previous.ticks) * Double(scale.numer) / Double(scale.denom)
        return .value(ns / 1e9 / elapsed * 100, unit: "%", source: "proc_pid_rusage")
    }
}

struct HostCounters {
    let ticks: [UInt64]

    static func read(_ host: host_t) -> Self? {
        var info = host_cpu_load_info_data_t()
        let size = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / 4)
        var count = size
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard status == KERN_SUCCESS, count == size else { return nil }
        let t = info.cpu_ticks
        return Self(ticks: [t.0, t.1, t.3, t.2].map(UInt64.init))
    }

    func cpu(after previous: Self?) -> Reading {
        guard let previous, zip(ticks, previous.ticks).allSatisfy(>=) else { return .unavailable(.firstSample) }
        let delta = zip(ticks, previous.ticks).map(-)
        let total = delta.reduce(0, +)
        guard total > 0 else { return .unavailable(.failed) }
        return .value(100 * Double(delta.prefix(3).reduce(0, +)) / Double(total), unit: "%", source: "HOST_CPU_LOAD_INFO")
    }

    static func memory(_ host: host_t, total: UInt64) -> Reading {
        var info = vm_statistics64_data_t()
        let size = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / 4)
        var count = size
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard status == KERN_SUCCESS, count == size else { return .unavailable(.failed) }
        let pages = max(Int(info.internal_page_count) - Int(info.purgeable_count), 0)
            + Int(info.wire_count) + Int(info.compressor_page_count)
        var page: vm_size_t = 0
        guard host_page_size(host, &page) == KERN_SUCCESS else { return .unavailable(.failed) }
        guard page > 0, total > 0, UInt64(pages) <= total / UInt64(page) else { return .unavailable(.failed) }
        return .value(Double(UInt64(pages) * UInt64(page)), unit: "B", source: "HOST_VM_INFO64")
    }

    static func gpu() -> Reading {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator)
            == KERN_SUCCESS else { return .unavailable(.failed) }
        defer { IOObjectRelease(iterator) }
        let device = IOIteratorNext(iterator)
        guard device != 0 else { return .unavailable(.unsupported("未找到 GPU 设备")) }
        defer { IOObjectRelease(device) }
        let extra = IOIteratorNext(iterator)
        if extra != 0 {
            IOObjectRelease(extra)
            return .unavailable(.unsupported("不支持多设备合并"))
        }
        guard IOIteratorIsValid(iterator) != 0,
              let stats = IORegistryEntryCreateCFProperty(device, "PerformanceStatistics" as CFString, nil, 0)?
                .takeRetainedValue() as? [String: Any],
              let n = stats["Device Utilization %"] as? NSNumber, CFGetTypeID(n) == CFNumberGetTypeID(),
              (0...100).contains(n.doubleValue) else { return .unavailable(.failed) }
        return .value(n.doubleValue, unit: "%", source: "IOAccelerator · Device Utilization %")
    }
}

struct ProcessGPUCounters {
    private var clients: [UInt64: [UInt64]] = [:]

    func estimate(after previous: Self?, interval: Duration?) -> Reading {
        guard let previous, let interval, interval > .zero, clients.keys == previous.clients.keys else {
            return .unavailable(.firstSample)
        }
        var elapsed = 0.0
        for (id, times) in clients {
            guard let old = previous.clients[id], old.count == times.count else { return .unavailable(.firstSample) }
            for (current, prior) in zip(times, old) {
                guard current >= prior else { return .unavailable(.firstSample) }
                elapsed += Double(current - prior)
            }
        }
        // 驱动累计时间按纳秒估算，并行队列的时间可能重叠。
        let percent = elapsed / 1e9 / interval.secondsValue * 100
        return .value(min(percent, 100), unit: "%", source: "AGX accumulatedGPUTime 估算")
    }

    static func read() -> [pid_t: Self] {
        var devices: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &devices)
                == KERN_SUCCESS else { return [:] }
        defer { IOObjectRelease(devices) }
        var result: [pid_t: Self] = [:]
        while case let device = IOIteratorNext(devices), device != 0 {
            defer { IOObjectRelease(device) }
            var clients: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(device, kIOServicePlane, &clients) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(clients) }
            while case let client = IOIteratorNext(clients), client != 0 {
                defer { IOObjectRelease(client) }
                var id: UInt64 = 0
                guard IOObjectConformsTo(client, "AGXDeviceUserClient") != 0,
                      IORegistryEntryGetRegistryEntryID(client, &id) == KERN_SUCCESS,
                      let usage = IORegistryEntryCreateCFProperty(client, "AppUsage" as CFString, nil, 0)?
                        .takeRetainedValue() as? [[String: Any]],
                      !usage.isEmpty,
                      let creator = IORegistryEntryCreateCFProperty(client, "IOUserClientCreator" as CFString, nil, 0)?
                        .takeRetainedValue() as? String,
                      creator.hasPrefix("pid "), let pid = pid_t(creator.dropFirst(4).prefix(while: \.isNumber))
                else { continue }
                let times = usage.compactMap { $0["accumulatedGPUTime"] as? UInt64 }
                guard times.count == usage.count else { continue }
                result[pid, default: Self()].clients[id] = times
            }
        }
        return result
    }
}
