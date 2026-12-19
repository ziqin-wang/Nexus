import Foundation

public struct CPUSample: Sendable, Equatable {
    /// 0…1 across all cores.
    public var total: Double
    public var user: Double
    public var system: Double
    /// 0…1 per logical core, in the order the kernel reports them.
    public var perCore: [Double]

    public init(total: Double, user: Double, system: Double, perCore: [Double]) {
        self.total = total
        self.user = user
        self.system = system
        self.perCore = perCore
    }
}

public enum MemoryPressure: String, Sendable, Equatable, Codable {
    case normal, warning, critical

    public var title: String {
        switch self {
        case .normal: L("Normal")
        case .warning: L("Elevated")
        case .critical: L("Critical")
        }
    }
}

public struct MemorySample: Sendable, Equatable {
    public var total: UInt64
    public var appMemory: UInt64
    public var wired: UInt64
    public var compressed: UInt64
    public var cachedFiles: UInt64
    public var free: UInt64
    public var pressure: MemoryPressure
    /// 0…1, derived from the kernel's memorystatus level when available.
    public var pressureLevel: Double?
    public var swapUsed: UInt64
    public var swapTotal: UInt64

    public init(total: UInt64, appMemory: UInt64, wired: UInt64, compressed: UInt64, cachedFiles: UInt64, free: UInt64, pressure: MemoryPressure, pressureLevel: Double?, swapUsed: UInt64, swapTotal: UInt64) {
        self.total = total
        self.appMemory = appMemory
        self.wired = wired
        self.compressed = compressed
        self.cachedFiles = cachedFiles
        self.free = free
        self.pressure = pressure
        self.pressureLevel = pressureLevel
        self.swapUsed = swapUsed
        self.swapTotal = swapTotal
    }

    /// Memory in use the way Activity Monitor defines it: app + wired + compressed.
    public var used: UInt64 { appMemory &+ wired &+ compressed }
    public var usedFraction: Double { total > 0 ? min(1, Double(used) / Double(total)) : 0 }
}

public struct DiskSample: Sendable, Equatable {
    public var total: UInt64
    public var available: UInt64
    public var readBytesPerSecond: Measured<Double>
    public var writeBytesPerSecond: Measured<Double>

    public init(total: UInt64, available: UInt64, readBytesPerSecond: Measured<Double>, writeBytesPerSecond: Measured<Double>) {
        self.total = total
        self.available = available
        self.readBytesPerSecond = readBytesPerSecond
        self.writeBytesPerSecond = writeBytesPerSecond
    }

    public var used: UInt64 { total > available ? total - available : 0 }
    public var usedFraction: Double { total > 0 ? Double(used) / Double(total) : 0 }
}

public enum BatteryState: String, Sendable, Equatable {
    case charging, discharging, charged, pluggedNotCharging

    public var title: String {
        switch self {
        case .charging: L("Charging")
        case .discharging: L("On battery")
        case .charged: L("Fully charged")
        case .pluggedNotCharging: L("Plugged in, not charging")
        }
    }
}

public struct BatterySample: Sendable, Equatable {
    public var level: Double
    public var state: BatteryState
    public var minutesRemaining: Int?
    public var cycleCount: Int?
    /// Full-charge capacity relative to design capacity (0…1+).
    public var healthFraction: Double?
    public var condition: String?
    public var temperatureCelsius: Double?
    /// Positive while discharging (system draw), negative while charging (into battery).
    public var batteryPowerWatts: Double?
    public var adapterWatts: Double?

    public init(level: Double, state: BatteryState, minutesRemaining: Int? = nil, cycleCount: Int? = nil, healthFraction: Double? = nil, condition: String? = nil, temperatureCelsius: Double? = nil, batteryPowerWatts: Double? = nil, adapterWatts: Double? = nil) {
        self.level = level
        self.state = state
        self.minutesRemaining = minutesRemaining
        self.cycleCount = cycleCount
        self.healthFraction = healthFraction
        self.condition = condition
        self.temperatureCelsius = temperatureCelsius
        self.batteryPowerWatts = batteryPowerWatts
        self.adapterWatts = adapterWatts
    }
}

/// System-wide aggregate byte counters only. No interface names, addresses or peers.
public struct ThroughputSample: Sendable, Equatable {
    public var bytesInPerSecond: Double
    public var bytesOutPerSecond: Double

    public init(bytesInPerSecond: Double, bytesOutPerSecond: Double) {
        self.bytesInPerSecond = bytesInPerSecond
        self.bytesOutPerSecond = bytesOutPerSecond
    }
}

public enum ThermalLevel: String, Sendable, Equatable {
    case nominal, fair, serious, critical

    public init(_ state: ProcessInfo.ThermalState) {
        switch state {
        case .nominal: self = .nominal
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        @unknown default: self = .nominal
        }
    }

    public var title: String { L(rawValue.capitalized) }
}

public struct SystemSample: Sendable, Equatable {
    public var uptime: TimeInterval?
    public var thermal: ThermalLevel
    public var lowPowerMode: Bool
    public var chipName: String?
    public var logicalCores: Int
    public var performanceCores: Int?
    public var efficiencyCores: Int?
    /// SoC die temperature and package power have no public API on Apple silicon.
    public var socTemperature: Measured<Double>
    public var packagePower: Measured<Double>

    public init(uptime: TimeInterval?, thermal: ThermalLevel, lowPowerMode: Bool, chipName: String?, logicalCores: Int, performanceCores: Int?, efficiencyCores: Int?, socTemperature: Measured<Double> = .unavailable(.noPublicAPI), packagePower: Measured<Double> = .unavailable(.noPublicAPI)) {
        self.uptime = uptime
        self.thermal = thermal
        self.lowPowerMode = lowPowerMode
        self.chipName = chipName
        self.logicalCores = logicalCores
        self.performanceCores = performanceCores
        self.efficiencyCores = efficiencyCores
        self.socTemperature = socTemperature
        self.packagePower = packagePower
    }
}

public struct LocalSnapshot: Sendable, Equatable {
    public var timestamp: Date
    public var cpu: Measured<CPUSample>
    public var memory: Measured<MemorySample>
    public var disk: Measured<DiskSample>
    public var battery: Measured<BatterySample>
    public var network: Measured<ThroughputSample>
    public var system: SystemSample

    public init(timestamp: Date, cpu: Measured<CPUSample>, memory: Measured<MemorySample>, disk: Measured<DiskSample>, battery: Measured<BatterySample>, network: Measured<ThroughputSample>, system: SystemSample) {
        self.timestamp = timestamp
        self.cpu = cpu
        self.memory = memory
        self.disk = disk
        self.battery = battery
        self.network = network
        self.system = system
    }
}

/// History series identifiers for local metrics.
public enum LocalSeries: String, CaseIterable, Sendable {
    case cpu = "local.cpu"
    case cpuUser = "local.cpu.user"
    case cpuSystem = "local.cpu.system"
    case memory = "local.mem"
    case memoryPressure = "local.mem.pressure"
    case swap = "local.swap"
    case diskRead = "local.disk.read"
    case diskWrite = "local.disk.write"
    case netIn = "local.net.in"
    case netOut = "local.net.out"
    case battery = "local.battery"
    case batteryPower = "local.battery.power"
}
