import Foundation

/// Fictional servers used in Simulation mode. Names and hosts are invented; hosts use the
/// reserved `.test` TLD so they can never resolve to a real machine.
public enum SimulatedFleet {
    public static let alphaID = UUID(uuidString: "5E1A0000-0000-4000-8000-0000000000A1")!
    public static let betaID = UUID(uuidString: "5E1A0000-0000-4000-8000-0000000000B2")!
    public static let gammaID = UUID(uuidString: "5E1A0000-0000-4000-8000-0000000000C3")!

    public struct GPUProfile: Sendable {
        var name: String
        var memoryMiB: Double
        var powerLimit: Double
        /// Baseline utilisation 0…100 and amplitude of variation.
        var utilBase: Double
        var utilSwing: Double
        var memBase: Double
        var memSwing: Double
        var process: String?
    }

    public struct Profile: Sendable {
        public var seed: UInt64
        public var cpuModel: String
        public var cores: Int
        public var memoryGiB: Double
        public var diskTiB: Double
        public var cpuBase: Double
        public var cpuSwing: Double
        public var memBase: Double
        public var diskUsed: Double
        public var bootAge: TimeInterval
        public var gpus: [GPUProfile]
        /// Period and offline window (seconds into the period) to exercise offline handling.
        public var outage: (period: Double, start: Double, length: Double)?

        public func isOffline(at date: Date) -> Bool {
            guard let o = outage else { return false }
            let t = date.timeIntervalSince1970.truncatingRemainder(dividingBy: o.period)
            return t >= o.start && t < o.start + o.length
        }

        public func snapshot(at date: Date, includeProcesses: Bool) -> ServerSnapshot {
            let t = date.timeIntervalSince1970
            let cpu = clamp(cpuBase + (Noise.fractal(seed, t / 40) - 0.5) * 2 * cpuSwing, 0.01, 0.99)
            let mem = clamp(memBase + (Noise.smooth(seed &+ 3, t / 300) - 0.5) * 0.08, 0.05, 0.97)
            let memTotal = UInt64(memoryGiB * 1_073_741_824)
            let diskTotal = UInt64(diskTiB * 1_099_511_627_776)
            let load = Double(cores) * cpu
            var stats: [GPUStat] = []
            var procs: [GPUProcess] = []
            for (i, g) in gpus.enumerated() {
                let s = seed &+ UInt64(i * 101)
                let util = clamp(g.utilBase + (Noise.fractal(s, t / 25) - 0.5) * 2 * g.utilSwing, 0, 100)
                let memUsed = clamp(g.memBase + (Noise.smooth(s &+ 9, t / 200) - 0.5) * 2 * g.memSwing, 0.005, 0.995) * g.memoryMiB
                let temp = 34 + util * 0.42 + Noise.smooth(s &+ 5, t / 60) * 4
                let power = g.powerLimit * (0.18 + 0.78 * util / 100)
                stats.append(GPUStat(index: i, name: g.name, uuid: "GPU-SIM-\(String(seed, radix: 16).prefix(6))-\(i)",
                                     utilization: util.rounded(), memoryUsedMiB: memUsed.rounded(), memoryTotalMiB: g.memoryMiB,
                                     temperatureC: temp.rounded(), powerDrawW: (power * 10).rounded() / 10, powerLimitW: g.powerLimit))
                if let p = g.process, util > 8 {
                    procs.append(GPUProcess(pid: 41_000 + i * 17 + Int(seed % 97), processName: p, usedMemoryMiB: (memUsed * 0.96).rounded(), gpuIndex: i))
                }
            }
            return ServerSnapshot(
                timestamp: date, cpuModel: cpuModel, cpuCores: cores, cpuUsage: cpu,
                load: LoadAverage(one: load, five: load * 0.95, fifteen: load * 0.9),
                memoryTotal: memTotal, memoryUsed: UInt64(Double(memTotal) * mem),
                diskTotal: diskTotal, diskUsed: UInt64(Double(diskTotal) * diskUsed),
                uptime: bootAge + t.truncatingRemainder(dividingBy: 86_400 * 30),
                gpuAvailability: gpus.isEmpty ? .notDetected : .present,
                gpus: stats, gpuProcesses: includeProcesses && !gpus.isEmpty ? procs : nil)
        }
    }

    static func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double { min(hi, max(lo, v)) }

    public static let alpha = Profile(
        seed: Noise.seed("alpha"), cpuModel: "AMD EPYC 7763 64-Core Processor", cores: 128, memoryGiB: 1_024, diskTiB: 7.0,
        cpuBase: 0.46, cpuSwing: 0.16, memBase: 0.58, diskUsed: 0.63, bootAge: 3_100_000,
        gpus: (0..<4).map { _ in GPUProfile(name: "NVIDIA A100-SXM4-80GB", memoryMiB: 81_920, powerLimit: 400, utilBase: 91, utilSwing: 9, memBase: 0.86, memSwing: 0.04, process: "python") },
        outage: nil)

    public static let beta = Profile(
        seed: Noise.seed("beta"), cpuModel: "Intel(R) Xeon(R) Gold 6338 CPU @ 2.00GHz", cores: 64, memoryGiB: 512, diskTiB: 3.5,
        cpuBase: 0.18, cpuSwing: 0.1, memBase: 0.34, diskUsed: 0.41, bootAge: 820_000,
        gpus: [
            GPUProfile(name: "NVIDIA GeForce RTX 4090", memoryMiB: 24_564, powerLimit: 450, utilBase: 64, utilSwing: 22, memBase: 0.62, memSwing: 0.08, process: "python"),
            GPUProfile(name: "NVIDIA GeForce RTX 4090", memoryMiB: 24_564, powerLimit: 450, utilBase: 0.6, utilSwing: 0.6, memBase: 0.012, memSwing: 0.002, process: nil),
        ],
        outage: nil)

    public static let gamma = Profile(
        seed: Noise.seed("gamma"), cpuModel: "AMD EPYC 9654 96-Core Processor", cores: 192, memoryGiB: 1_536, diskTiB: 15.0,
        cpuBase: 0.72, cpuSwing: 0.14, memBase: 0.71, diskUsed: 0.82, bootAge: 9_400_000,
        gpus: (0..<8).map { i in
            GPUProfile(name: "NVIDIA H100 80GB HBM3", memoryMiB: 81_559, powerLimit: 700,
                       utilBase: i == 6 ? 12 : 82, utilSwing: i == 6 ? 10 : 14,
                       memBase: i == 3 ? 0.955 : (i == 6 ? 0.2 : 0.78), memSwing: i == 3 ? 0.02 : 0.06,
                       process: i == 6 ? "jupyter-kernel" : "torchrun")
        },
        outage: (period: 540, start: 360, length: 110))

    /// Profiles for the seeded servers; any other simulated server gets a generic CPU-only profile.
    public static func profile(for server: ServerConfig) -> Profile {
        switch server.id {
        case alphaID: return alpha
        case betaID: return beta
        case gammaID: return gamma
        default:
            let seed = Noise.seed(server.id.uuidString)
            return Profile(seed: seed, cpuModel: "Simulated x86_64 CPU", cores: 16, memoryGiB: 64, diskTiB: 1,
                           cpuBase: 0.2 + Noise.lattice(seed, 1) * 0.4, cpuSwing: 0.12, memBase: 0.3 + Noise.lattice(seed, 2) * 0.4,
                           diskUsed: 0.5, bootAge: 400_000, gpus: [], outage: nil)
        }
    }
}
