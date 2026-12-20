import Foundation

public enum SSHAuthMethod: Codable, Sendable, Hashable {
    /// Use the running ssh-agent. NEXUS never reads keys.
    case agent
    /// Path to a private key the user selected. Passed to ssh with `-i`; NEXUS never opens it.
    case identityFile(path: String)

    public var title: String {
        switch self {
        case .agent: L("SSH agent")
        case .identityFile: L("Identity file")
        }
    }
}

public struct ServerConfig: Codable, Identifiable, Sendable, Hashable {
    public var id: UUID
    public var name: String
    public var host: String
    public var port: Int
    public var username: String
    public var auth: SSHAuthMethod
    /// Seconds between polls while the window is visible. Minimum 10 s in Live mode.
    public var pollInterval: TimeInterval
    public var tags: [String]
    /// Monitoring is off until the user turns it on.
    public var monitoringEnabled: Bool
    public var collectGPU: Bool
    /// The user explicitly authorised listing GPU compute processes.
    public var allowProcessList: Bool
    public var gpuMemoryAlertThreshold: Double
    public var gpuIdleUtilizationThreshold: Double
    public var gpuIdleMinutes: Double
    public var notes: String
    public var createdAt: Date
    /// ssh_config `Host` name of the SSH host this server corresponds to (links Servers ↔ SSH).
    public var sshAlias: String?
    public var useSystemAlias: Bool?

    public init(id: UUID = UUID(), name: String, host: String, port: Int = 22, username: String, auth: SSHAuthMethod = .agent, pollInterval: TimeInterval = 30, tags: [String] = [], monitoringEnabled: Bool = false, collectGPU: Bool = true, allowProcessList: Bool = false, gpuMemoryAlertThreshold: Double = 0.92, gpuIdleUtilizationThreshold: Double = 5, gpuIdleMinutes: Double = 10, notes: String = "", createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.username = username
        self.auth = auth
        self.pollInterval = pollInterval
        self.tags = tags
        self.monitoringEnabled = monitoringEnabled
        self.collectGPU = collectGPU
        self.allowProcessList = allowProcessList
        self.gpuMemoryAlertThreshold = gpuMemoryAlertThreshold
        self.gpuIdleUtilizationThreshold = gpuIdleUtilizationThreshold
        self.gpuIdleMinutes = gpuIdleMinutes
        self.notes = notes
        self.createdAt = createdAt
    }

    /// Validates every field that can reach a process argument.
    public func validated() throws -> ServerConfig {
        var copy = self
        copy.name = try InputValidator.displayName(name, field: "Server name")
        copy.host = try InputValidator.host(host)
        copy.port = try InputValidator.port(port)
        copy.username = try InputValidator.username(username)
        if case .identityFile(let path) = auth {
            copy.auth = .identityFile(path: try InputValidator.filePath(path))
        }
        guard (5...3_600).contains(pollInterval) else { throw ValidationError.outOfRange("Poll interval") }
        guard (0.1...1).contains(gpuMemoryAlertThreshold) else { throw ValidationError.outOfRange("VRAM threshold") }
        copy.tags = try tags.map(InputValidator.tag)
        copy.notes = try InputValidator.optionalText(notes, field: "Notes")
        if let a = sshAlias, !a.trimmingCharacters(in: .whitespaces).isEmpty {
            copy.sshAlias = try InputValidator.sshAlias(a)
        } else {
            if useSystemAlias == true { throw ValidationError.invalidPath }
            copy.sshAlias = nil
        }
        return copy
    }
}

public struct LoadAverage: Sendable, Equatable, Codable {
    public var one: Double
    public var five: Double
    public var fifteen: Double

    public init(one: Double, five: Double, fifteen: Double) {
        self.one = one
        self.five = five
        self.fifteen = fifteen
    }
}

public struct GPUStat: Sendable, Equatable, Codable, Identifiable {
    public var index: Int
    public var name: String
    public var uuid: String?
    /// 0…100
    public var utilization: Double?
    public var memoryUsedMiB: Double?
    public var memoryTotalMiB: Double?
    public var temperatureC: Double?
    public var powerDrawW: Double?
    public var powerLimitW: Double?

    public var id: Int { index }

    public init(index: Int, name: String, uuid: String? = nil, utilization: Double?, memoryUsedMiB: Double?, memoryTotalMiB: Double?, temperatureC: Double?, powerDrawW: Double?, powerLimitW: Double?) {
        self.index = index
        self.name = name
        self.uuid = uuid
        self.utilization = utilization
        self.memoryUsedMiB = memoryUsedMiB
        self.memoryTotalMiB = memoryTotalMiB
        self.temperatureC = temperatureC
        self.powerDrawW = powerDrawW
        self.powerLimitW = powerLimitW
    }

    public var memoryFraction: Double? {
        guard let used = memoryUsedMiB, let total = memoryTotalMiB, total > 0 else { return nil }
        return min(1, used / total)
    }
}

public struct GPUProcess: Sendable, Equatable, Codable, Identifiable {
    public var pid: Int
    public var processName: String
    public var usedMemoryMiB: Double?
    public var gpuIndex: Int?

    public var id: String { "\(gpuIndex ?? -1)-\(pid)" }

    public init(pid: Int, processName: String, usedMemoryMiB: Double?, gpuIndex: Int?) {
        self.pid = pid
        self.processName = processName
        self.usedMemoryMiB = usedMemoryMiB
        self.gpuIndex = gpuIndex
    }
}

public enum GPUAvailability: String, Sendable, Equatable, Codable {
    case present
    case notDetected
    case disabled
}

public struct ServerSnapshot: Sendable, Equatable {
    public var timestamp: Date
    public var cpuModel: String?
    public var cpuCores: Int?
    public var cpuUsage: Double?
    public var load: LoadAverage?
    public var memoryTotal: UInt64?
    public var memoryUsed: UInt64?
    public var diskTotal: UInt64?
    public var diskUsed: UInt64?
    public var uptime: TimeInterval?
    public var gpuAvailability: GPUAvailability
    public var gpus: [GPUStat]
    /// nil when the user has not authorised process listing.
    public var gpuProcesses: [GPUProcess]?
    public var collectionLatency: TimeInterval?

    public init(timestamp: Date, cpuModel: String? = nil, cpuCores: Int? = nil, cpuUsage: Double? = nil, load: LoadAverage? = nil, memoryTotal: UInt64? = nil, memoryUsed: UInt64? = nil, diskTotal: UInt64? = nil, diskUsed: UInt64? = nil, uptime: TimeInterval? = nil, gpuAvailability: GPUAvailability = .notDetected, gpus: [GPUStat] = [], gpuProcesses: [GPUProcess]? = nil, collectionLatency: TimeInterval? = nil) {
        self.timestamp = timestamp
        self.cpuModel = cpuModel
        self.cpuCores = cpuCores
        self.cpuUsage = cpuUsage
        self.load = load
        self.memoryTotal = memoryTotal
        self.memoryUsed = memoryUsed
        self.diskTotal = diskTotal
        self.diskUsed = diskUsed
        self.uptime = uptime
        self.gpuAvailability = gpuAvailability
        self.gpus = gpus
        self.gpuProcesses = gpuProcesses
        self.collectionLatency = collectionLatency
    }

    public var memoryFraction: Double? {
        guard let u = memoryUsed, let t = memoryTotal, t > 0 else { return nil }
        return Double(u) / Double(t)
    }

    public var diskFraction: Double? {
        guard let u = diskUsed, let t = diskTotal, t > 0 else { return nil }
        return Double(u) / Double(t)
    }

    public var averageGPUUtilization: Double? {
        let values = gpus.compactMap(\.utilization)
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }
}

public enum ServerConnectionState: Sendable, Equatable {
    case notMonitored
    case connecting
    case online
    /// Last poll failed but the failure threshold has not been reached yet.
    case retrying(failures: Int, lastError: LocalizedText)
    case offline(since: Date, lastError: LocalizedText)

    public var title: String {
        switch self {
        case .notMonitored: L("Not monitored")
        case .connecting: L("Connecting")
        case .online: L("Online")
        case .retrying: L("Retrying")
        case .offline: L("Offline")
        }
    }

    public var isOnline: Bool { if case .online = self { return true }; return false }
    public var isOffline: Bool { if case .offline = self { return true }; return false }
}

public struct ServerRuntime: Sendable, Equatable {
    public var state: ServerConnectionState = .notMonitored
    public var latest: ServerSnapshot?
    public var lastSuccess: Date?
    public var lastAttempt: Date?
    public var nextAttempt: Date?
    public var consecutiveFailures = 0

    public init() {}
}

/// History series for a server, namespaced by its id.
public enum ServerSeries {
    public static func cpu(_ id: UUID) -> String { "srv.\(id.uuidString).cpu" }
    public static func memory(_ id: UUID) -> String { "srv.\(id.uuidString).mem" }
    public static func gpuUtil(_ id: UUID, _ gpu: Int) -> String { "srv.\(id.uuidString).gpu.\(gpu).util" }
    public static func gpuMemory(_ id: UUID, _ gpu: Int) -> String { "srv.\(id.uuidString).gpu.\(gpu).mem" }
}
