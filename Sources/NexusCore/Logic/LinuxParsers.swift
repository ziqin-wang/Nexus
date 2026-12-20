import Foundation

/// Parsers for the read-only output of the fixed remote query. Pure and defensive:
/// malformed input yields nil fields, never a crash or a fabricated number.
public enum LinuxParsers {
    public struct CPUTicks: Equatable, Sendable {
        public var busy: UInt64
        public var total: UInt64
    }

    /// Parses the aggregate `cpu` line of /proc/stat.
    public static func procStatCPU(_ line: String) -> CPUTicks? {
        let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
        guard parts.first == "cpu", parts.count >= 5 else { return nil }
        let values = parts.dropFirst().prefix(8).compactMap { UInt64($0) }
        guard values.count == min(8,parts.count-1), values.allSatisfy({ $0 <= UInt64.max/8 }) else { return nil }
        let idle = values[3] + (values.count > 4 ? values[4] : 0) // idle + iowait
        let total = values.reduce(0, +)
        return CPUTicks(busy: total - idle, total: total)
    }

    /// CPU utilisation (0…1) between two /proc/stat samples.
    public static func cpuUsage(from a: CPUTicks, to b: CPUTicks) -> Double? {
        guard b.total > a.total, b.busy >= a.busy else { return nil }
        let usage = Double(b.busy - a.busy) / Double(b.total - a.total)
        return SeriesMath.sanitize(usage, in: 0...1)
    }

    public static func meminfo(_ text: String) -> (total: UInt64, used: UInt64)? {
        var values: [String: UInt64] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let number = parts[1].split(separator: " ").first.flatMap { UInt64($0) }
            if let number, number <= UInt64.max/4096 { values[String(parts[0])] = number * 1_024 }
        }
        guard let total = values["MemTotal"], total > 0 else { return nil }
        let available = values["MemAvailable"]
            ?? ((values["MemFree"] ?? 0) + (values["Buffers"] ?? 0) + (values["Cached"] ?? 0))
        return (total, total > available ? total - available : 0)
    }

    /// `df -P -k /` output.
    public static func diskUsage(_ text: String) -> (total: UInt64, used: UInt64)? {
        let lines = text.split(separator: "\n")
        guard lines.count >= 2 else { return nil }
        let cols = lines[1].split(whereSeparator: { $0 == " " || $0 == "\t" })
        guard cols.count >= 4, let blocks = UInt64(cols[1]), let used = UInt64(cols[2]), blocks > 0, blocks <= UInt64.max/1024, used <= blocks else { return nil }
        return (blocks * 1_024, used * 1_024)
    }

    public static func loadAverage(_ text: String) -> LoadAverage? {
        let parts = text.split(separator: " ")
        guard parts.count >= 3, let a = Double(parts[0]), let b = Double(parts[1]), let c = Double(parts[2]),
              a.isFinite, b.isFinite, c.isFinite, a >= 0, b >= 0, c >= 0 else { return nil }
        return LoadAverage(one: a, five: b, fifteen: c)
    }

    public static func uptime(_ text: String) -> TimeInterval? {
        guard let first = text.split(separator: " ").first, let v = Double(first), v.isFinite, v < 1e12, v >= 0 else { return nil }
        return v
    }

    public static func cpuModel(_ text: String) -> String? {
        guard let line = text.split(separator: "\n").first(where: { $0.lowercased().hasPrefix("model name") }) else { return nil }
        let parts = line.split(separator: ":", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        let model = parts[1].trimmingCharacters(in: .whitespaces)
        return model.isEmpty ? nil : String(model.prefix(120))
    }

    private static func csvFields(_ line: Substring) -> [String] {
        line.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// nvidia-smi numeric field; "[N/A]", "[Not Supported]" and garbage become nil.
    static func smiNumber(_ s: String) -> Double? {
        guard let v = Double(s), v.isFinite, v >= 0 else { return nil }
        return v
    }

    /// `nvidia-smi --query-gpu=index,name,uuid,utilization.gpu,memory.used,memory.total,temperature.gpu,power.draw,power.limit --format=csv,noheader,nounits`
    public static func nvidiaGPUs(_ text: String) -> [GPUStat] {
        text.split(separator: "\n").compactMap { line in
            let f = csvFields(line)
            guard f.count >= 9, let index = Int(f[0]) else { return nil }
            return GPUStat(
                index: index,
                name: String(f[1].prefix(80)),
                uuid: f[2].isEmpty ? nil : f[2],
                utilization: smiNumber(f[3]).flatMap { SeriesMath.sanitize($0, in: 0...100) },
                memoryUsedMiB: smiNumber(f[4]),
                memoryTotalMiB: smiNumber(f[5]),
                temperatureC: smiNumber(f[6]).flatMap { SeriesMath.sanitize($0, in: 0...150) },
                powerDrawW: smiNumber(f[7]),
                powerLimitW: smiNumber(f[8])
            )
        }
    }

    /// `nvidia-smi --query-compute-apps=gpu_uuid,pid,process_name,used_memory --format=csv,noheader,nounits`
    public static func nvidiaProcesses(_ text: String, gpus: [GPUStat]) -> [GPUProcess] {
        text.split(separator: "\n").compactMap { line in
            let f = csvFields(line)
            guard f.count >= 4, let pid = Int(f[1]) else { return nil }
            let gpuIndex = gpus.first(where: { $0.uuid == f[0] })?.index
            let name = (f[2] as NSString).lastPathComponent
            return GPUProcess(pid: pid, processName: String(name.prefix(80)), usedMemoryMiB: smiNumber(f[3]), gpuIndex: gpuIndex)
        }
    }

    /// Splits combined output into sections delimited by `@@NEXUS:<NAME>` lines.
    public static func sections(_ output: String) -> [String: String] {
        var result: [String: String] = [:]
        var current: String?
        var buffer: [Substring] = []
        func flush() {
            if let current { result[current] = buffer.joined(separator: "\n") }
            buffer.removeAll()
        }
        for line in output.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix(RemoteQuery.marker) {
                flush()
                current = String(line.dropFirst(RemoteQuery.marker.count)).trimmingCharacters(in: .whitespaces)
            } else if current != nil {
                buffer.append(line)
            }
        }
        flush()
        return result
    }

    /// Builds a snapshot from the sectioned output of `RemoteQuery.script`.
    public static func snapshot(from output: String, timestamp: Date, includeProcesses: Bool) -> ServerSnapshot {
        let s = sections(output)
        var snap = ServerSnapshot(timestamp: timestamp)
        if let cpu = s["CPU"] {
            let lines = cpu.split(separator: "\n").map(String.init)
            if lines.count >= 2, let a = procStatCPU(lines[0]), let b = procStatCPU(lines[1]) {
                snap.cpuUsage = cpuUsage(from: a, to: b)
            }
        }
        snap.cpuCores = s["NPROC"].flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }.flatMap { $0 > 0 ? $0 : nil }
        snap.cpuModel = s["MODEL"].flatMap(cpuModel)
        if let mem = s["MEM"].flatMap(meminfo) { snap.memoryTotal = mem.total; snap.memoryUsed = mem.used }
        if let disk = s["DISK"].flatMap(diskUsage) { snap.diskTotal = disk.total; snap.diskUsed = disk.used }
        snap.load = s["LOAD"].flatMap(loadAverage)
        snap.uptime = s["UPTIME"].flatMap(uptime)
        if let gpu = s["GPU"] {
            if gpu.contains(RemoteQuery.noGPUMarker) {
                snap.gpuAvailability = .notDetected
            } else {
                snap.gpus = nvidiaGPUs(gpu)
                snap.gpuAvailability = snap.gpus.isEmpty ? .notDetected : .present
            }
        } else {
            snap.gpuAvailability = .disabled
        }
        if includeProcesses, let apps = s["GPUAPPS"], !apps.contains(RemoteQuery.noGPUMarker) {
            snap.gpuProcesses = nvidiaProcesses(apps, gpus: snap.gpus)
        }
        return snap
    }
}

/// The only command NEXUS ever sends to a server. It is assembled exclusively from
/// constants below; no user-supplied text is interpolated. Every step is read-only.
public enum RemoteQuery {
    public static let marker = "@@NEXUS:"
    public static let noGPUMarker = "NEXUS_NO_GPU"

    static let base: [(String, String)] = [
        ("CPU", "head -n1 /proc/stat; sleep 0.5; head -n1 /proc/stat"),
        ("NPROC", "nproc 2>/dev/null || getconf _NPROCESSORS_ONLN"),
        ("MODEL", "grep -m1 -i \"model name\" /proc/cpuinfo"),
        ("MEM", "head -n 5 /proc/meminfo"),
        ("DISK", "df -P -k /"),
        ("LOAD", "cat /proc/loadavg"),
        ("UPTIME", "cat /proc/uptime"),
    ]

    static let gpu = ("GPU", "if command -v nvidia-smi >/dev/null 2>&1; then nvidia-smi --query-gpu=index,name,uuid,utilization.gpu,memory.used,memory.total,temperature.gpu,power.draw,power.limit --format=csv,noheader,nounits; else echo \(noGPUMarker); fi")

    static let gpuApps = ("GPUAPPS", "if command -v nvidia-smi >/dev/null 2>&1; then nvidia-smi --query-compute-apps=gpu_uuid,pid,process_name,used_memory --format=csv,noheader,nounits; else echo \(noGPUMarker); fi")

    public static func script(includeGPU: Bool, includeProcesses: Bool) -> String {
        var steps = base
        if includeGPU { steps.append(gpu) }
        if includeGPU && includeProcesses { steps.append(gpuApps) }
        let body = steps.map { "echo \"\(marker)\($0.0)\"; \($0.1)" }.joined(separator: "; ")
        return "LC_ALL=C; export LC_ALL; \(body)"
    }

    /// The script wrapped for `ssh`: run by `sh` regardless of the remote login shell.
    /// The script contains no single quotes, so single-quoting it is lossless.
    public static func remoteCommand(includeGPU: Bool, includeProcesses: Bool) -> String {
        let script = self.script(includeGPU: includeGPU, includeProcesses: includeProcesses)
        precondition(!script.contains("'"), "Remote script must not contain single quotes")
        return "exec /bin/sh -c '\(script)'"
    }

    /// All commands the script may run. Used by tests to enforce the read-only allow-list.
    public static var allowedPrograms: Set<String> {
        ["head", "sleep", "nproc", "getconf", "grep", "df", "cat", "command", "nvidia-smi", "echo", "export", "LC_ALL=C;"]
    }
}
