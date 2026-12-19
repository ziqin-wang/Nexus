import Foundation
import Darwin
import IOKit
import IOKit.ps

public protocol LocalMetricsProvider: Sendable {
    func sample(options: LocalSamplingOptions) async -> LocalSnapshot
}

public struct LocalSamplingOptions: Sendable, Equatable {
    public var network: Bool
    public var diskActivity: Bool
    public var batteryDetails: Bool

    public init(network: Bool = true, diskActivity: Bool = true, batteryDetails: Bool = true) {
        self.network = network
        self.diskActivity = diskActivity
        self.batteryDetails = batteryDetails
    }

    public init(_ privacy: PrivacySettings) {
        self.init(network: privacy.collectNetworkThroughput, diskActivity: privacy.collectDiskActivity, batteryDetails: privacy.collectBatteryDetails)
    }
}

/// Reads this Mac's metrics through documented, unprivileged interfaces:
/// Mach host statistics, sysctl, IOKit power sources and the IORegistry.
/// It never enumerates processes, connections, peers or other applications.
public actor SystemMetricsSampler: LocalMetricsProvider {
    private let host: mach_port_t = mach_host_self()
    private var previousCPU: [CPUTicks]?
    private var previousDisk: (date: Date, read: UInt64, write: UInt64)?
    private var previousNet: (date: Date, input: UInt64, output: UInt64)?
    private let staticInfo: (chip: String?, logical: Int, perf: Int?, eff: Int?)

    public init() {
        staticInfo = (
            Sysctl.string("machdep.cpu.brand_string"),
            ProcessInfo.processInfo.activeProcessorCount,
            Sysctl.int("hw.perflevel0.logicalcpu"),
            Sysctl.int("hw.perflevel1.logicalcpu")
        )
    }

    public func sample(options: LocalSamplingOptions) async -> LocalSnapshot {
        let now = Date()
        let info = ProcessInfo.processInfo
        let system = SystemSample(
            uptime: Sysctl.bootTime().map { now.timeIntervalSince($0) },
            thermal: ThermalLevel(info.thermalState),
            lowPowerMode: info.isLowPowerModeEnabled,
            chipName: staticInfo.chip,
            logicalCores: staticInfo.logical,
            performanceCores: staticInfo.perf,
            efficiencyCores: staticInfo.eff
        )
        return LocalSnapshot(
            timestamp: now,
            cpu: sampleCPU(),
            memory: sampleMemory(),
            disk: sampleDisk(now: now, activity: options.diskActivity),
            battery: PowerSources.sample(details: options.batteryDetails),
            network: options.network ? sampleNetwork(now: now) : .unavailable(.disabledByUser),
            system: system
        )
    }

    // MARK: CPU

    private func sampleCPU() -> Measured<CPUSample> {
        guard let current = CPUTicks.read(host: host) else { return .unavailable(.collectionFailed) }
        defer { previousCPU = current }
        guard let previous = previousCPU else { return .unavailable(.awaitingSample) }
        guard let usage = CPUTicks.usage(previous: previous, current: current) else { return .unavailable(.awaitingSample) }
        return .value(usage)
    }

    // MARK: Memory

    private func sampleMemory() -> Measured<MemorySample> {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let rc = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard rc == KERN_SUCCESS else { return .unavailable(.collectionFailed) }
        let page = UInt64(Sysctl.int("vm.pagesize") ?? Int(getpagesize()))
        let total = UInt64(ProcessInfo.processInfo.physicalMemory)
        let internalPages = UInt64(stats.internal_page_count)
        let purgeable = UInt64(stats.purgeable_count)
        let app = (internalPages > purgeable ? internalPages - purgeable : 0) * page
        let wired = UInt64(stats.wire_count) * page
        let compressed = UInt64(stats.compressor_page_count) * page
        let cached = (UInt64(stats.external_page_count) + purgeable) * page
        let used = app + wired + compressed
        let free = total > used + cached ? total - used - cached : 0

        let level = Sysctl.int("kern.memorystatus_vm_pressure_level")
        let pressure: MemoryPressure = level == 4 ? .critical : (level == 2 ? .warning : .normal)
        let freePercent = Sysctl.int("kern.memorystatus_level").map(Double.init)
        let swap = Sysctl.swapUsage()
        return .value(MemorySample(
            total: total, appMemory: app, wired: wired, compressed: compressed, cachedFiles: cached, free: free,
            pressure: pressure,
            pressureLevel: freePercent.flatMap { SeriesMath.sanitize(1 - $0 / 100, in: 0...1) },
            swapUsed: swap?.used ?? 0, swapTotal: swap?.total ?? 0
        ))
    }

    // MARK: Disk

    private func sampleDisk(now: Date, activity: Bool) -> Measured<DiskSample> {
        let root = URL(fileURLWithPath: "/")
        guard let values = try? root.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]),
              let total = values.volumeTotalCapacity, total > 0 else { return .unavailable(.collectionFailed) }
        let available = values.volumeAvailableCapacityForImportantUsage.map { UInt64(max(0, $0)) } ?? UInt64(values.volumeAvailableCapacity ?? 0)

        var read: Measured<Double> = .unavailable(.disabledByUser)
        var write: Measured<Double> = .unavailable(.disabledByUser)
        if activity {
            if let io = BlockStorage.totals() {
                if let prev = previousDisk, now > prev.date, io.read >= prev.read, io.write >= prev.write {
                    let dt = now.timeIntervalSince(prev.date)
                    read = .value(Double(io.read - prev.read) / dt)
                    write = .value(Double(io.write - prev.write) / dt)
                } else {
                    read = .unavailable(.awaitingSample); write = .unavailable(.awaitingSample)
                }
                previousDisk = (now, io.read, io.write)
            } else {
                read = .unavailable(.notSupported); write = .unavailable(.notSupported)
            }
        } else {
            previousDisk = nil
        }
        return .value(DiskSample(total: UInt64(total), available: min(UInt64(total), available), readBytesPerSecond: read, writeBytesPerSecond: write))
    }

    // MARK: Network (aggregate only)

    private func sampleNetwork(now: Date) -> Measured<ThroughputSample> {
        guard let totals = InterfaceCounters.aggregate() else { return .unavailable(.collectionFailed) }
        defer { previousNet = (now, totals.input, totals.output) }
        guard let prev = previousNet, now > prev.date, totals.input >= prev.input, totals.output >= prev.output else {
            return .unavailable(.awaitingSample)
        }
        let dt = now.timeIntervalSince(prev.date)
        return .value(ThroughputSample(bytesInPerSecond: Double(totals.input - prev.input) / dt,
                                       bytesOutPerSecond: Double(totals.output - prev.output) / dt))
    }
}

// MARK: - CPU ticks

public struct CPUTicks: Sendable, Equatable {
    public var user: UInt64
    public var system: UInt64
    public var idle: UInt64
    public var nice: UInt64

    public init(user: UInt64, system: UInt64, idle: UInt64, nice: UInt64) {
        self.user = user
        self.system = system
        self.idle = idle
        self.nice = nice
    }

    var total: UInt64 { user &+ system &+ idle &+ nice }

    static func read(host: mach_port_t) -> [CPUTicks]? {
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        var cpuCount: natural_t = 0
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cpuCount, &info, &infoCount) == KERN_SUCCESS, let info else { return nil }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: info)), vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.stride))
        }
        let stride = Int(CPU_STATE_MAX)
        return (0..<Int(cpuCount)).map { i in
            let base = i * stride
            return CPUTicks(user: UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_USER)])),
                            system: UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)])),
                            idle: UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)])),
                            nice: UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)])))
        }
    }

    /// Usage between two per-core samples. Handles 32-bit counter wrap by discarding the core.
    public static func usage(previous: [CPUTicks], current: [CPUTicks]) -> CPUSample? {
        guard previous.count == current.count, !current.isEmpty else { return nil }
        var perCore: [Double] = []
        var sumUser = 0.0, sumSystem = 0.0, sumTotal = 0.0, sumBusy = 0.0
        for (a, b) in zip(previous, current) {
            guard b.user >= a.user, b.system >= a.system, b.idle >= a.idle, b.nice >= a.nice else {
                perCore.append(0); continue
            }
            let user = Double(b.user - a.user + b.nice - a.nice)
            let sys = Double(b.system - a.system)
            let idle = Double(b.idle - a.idle)
            let total = user + sys + idle
            perCore.append(total > 0 ? (user + sys) / total : 0)
            sumUser += user; sumSystem += sys; sumTotal += total; sumBusy += user + sys
        }
        guard sumTotal > 0 else { return nil }
        return CPUSample(total: min(1, sumBusy / sumTotal), user: sumUser / sumTotal, system: sumSystem / sumTotal, perCore: perCore)
    }
}

// MARK: - sysctl helpers

enum Sysctl {
    static func int(_ name: String) -> Int? {
        var value: Int64 = 0
        var size = MemoryLayout<Int64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        if size == MemoryLayout<Int32>.size { return Int(Int32(truncatingIfNeeded: value)) }
        return Int(value)
    }

    static func string(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(decoding: buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    static func bootTime() -> Date? {
        var tv = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &tv, &size, nil, 0) == 0 else { return nil }
        return Date(timeIntervalSince1970: Double(tv.tv_sec) + Double(tv.tv_usec) / 1_000_000)
    }

    static func swapUsage() -> (used: UInt64, total: UInt64)? {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return nil }
        return (usage.xsu_used, usage.xsu_total)
    }
}

// MARK: - Interface counters

enum InterfaceCounters {
    /// Sums 64-bit byte counters of all non-loopback interfaces via NET_RT_IFLIST2.
    /// Only counters are read; interface names and addresses are ignored.
    static func aggregate() -> (input: UInt64, output: UInt64)? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &length, nil, 0) == 0, length > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &length, nil, 0) == 0 else { return nil }
        var input: UInt64 = 0, output: UInt64 = 0
        var offset = 0
        buffer.withUnsafeBytes { raw in
            while offset + MemoryLayout<if_msghdr>.size <= length {
                let header = raw.load(fromByteOffset: offset, as: if_msghdr.self)
                let msgLen = Int(header.ifm_msglen)
                guard msgLen > 0 else { break }
                if Int32(header.ifm_type) == RTM_IFINFO2, offset + MemoryLayout<if_msghdr2>.size <= length {
                    let msg = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    if (msg.ifm_flags & IFF_LOOPBACK) == 0 {
                        input &+= msg.ifm_data.ifi_ibytes
                        output &+= msg.ifm_data.ifi_obytes
                    }
                }
                offset += msgLen
            }
        }
        return (input, output)
    }
}

// MARK: - Block storage

enum BlockStorage {
    /// Cumulative bytes read/written across block storage drivers (IORegistry statistics).
    static func totals() -> (read: UInt64, write: UInt64)? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var read: UInt64 = 0, write: UInt64 = 0, found = false
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            guard let stats = IORegistryEntryCreateCFProperty(entry, "Statistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any] else { continue }
            if let r = stats["Bytes (Read)"] as? NSNumber { read &+= r.uint64Value; found = true }
            if let w = stats["Bytes (Write)"] as? NSNumber { write &+= w.uint64Value; found = true }
        }
        return found ? (read, write) : nil
    }
}

// MARK: - Power sources

enum PowerSources {
    static func sample(details: Bool) -> Measured<BatterySample> {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else {
            return .unavailable(.collectionFailed)
        }
        let batteryDescription = list.compactMap { IOPSGetPowerSourceDescription(blob, $0)?.takeUnretainedValue() as? [String: Any] }
            .first { ($0["Type"] as? String) == "InternalBattery" }
        guard let desc = batteryDescription else { return .unavailable(.notPresent) }

        let current = (desc["Current Capacity"] as? NSNumber)?.doubleValue ?? 0
        let max = (desc["Max Capacity"] as? NSNumber)?.doubleValue ?? 100
        let level = max > 0 ? Swift.min(1, current / max) : 0
        let onAC = (desc["Power Source State"] as? String) == "AC Power"
        let charging = (desc["Is Charging"] as? Bool) ?? false
        let charged = (desc["Is Charged"] as? Bool) ?? false
        let state: BatteryState = charging ? .charging : (onAC ? (charged || level >= 0.99 ? .charged : .pluggedNotCharging) : .discharging)
        var minutes: Int?
        if charging, let t = (desc["Time to Full Charge"] as? NSNumber)?.intValue, t > 0 { minutes = t }
        if !onAC, let t = (desc["Time to Empty"] as? NSNumber)?.intValue, t > 0 { minutes = t }

        var sample = BatterySample(level: level, state: state, minutesRemaining: minutes,
                                   condition: desc["BatteryHealthCondition"] as? String ?? desc["BatteryHealth"] as? String)
        guard details else { return .value(sample) }

        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        if service != 0 {
            defer { IOObjectRelease(service) }
            var props: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
               let dict = props?.takeRetainedValue() as? [String: Any] {
                func num(_ k: String) -> Double? { (dict[k] as? NSNumber)?.doubleValue }
                sample.cycleCount = (dict["CycleCount"] as? NSNumber)?.intValue
                if let design = num("DesignCapacity"), design > 0,
                   let full = num("AppleRawMaxCapacity") ?? num("NominalChargeCapacity") {
                    sample.healthFraction = SeriesMath.sanitize(full / design, in: 0...1.5)
                }
                if let t = num("Temperature") { sample.temperatureCelsius = SeriesMath.sanitize(t / 100, in: -20...90) }
                if let mv = num("Voltage"), let ma = (dict["InstantAmperage"] as? NSNumber).map({ Double(Int64(truncatingIfNeeded: $0.int64Value)) }) ?? num("Amperage") {
                    let amps = ma > 32_767 ? ma - 65_536 : ma
                    sample.batteryPowerWatts = SeriesMath.sanitize(-(mv * amps) / 1_000_000, in: -200...200)
                }
                if let adapter = dict["AdapterDetails"] as? [String: Any], let w = (adapter["Watts"] as? NSNumber)?.doubleValue, w > 0 {
                    sample.adapterWatts = w
                }
            }
        }
        return .value(sample)
    }
}
