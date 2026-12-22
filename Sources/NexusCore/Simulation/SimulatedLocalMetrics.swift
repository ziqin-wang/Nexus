import Foundation

/// Fictional metrics of a Mac that does not exist. Used by isolated development runs, so that
/// nothing about the real machine is ever read. Every value is computed from the clock alone.
public struct SimulatedLocalMetrics: LocalMetricsProvider {
    public init() {}

    public func sample(options: LocalSamplingOptions) async -> LocalSnapshot {
        let now = Date(), t = now.timeIntervalSince1970
        func wave(_ period: Double, _ shift: Double = 0) -> Double { (sin(t / period + shift) + 1) / 2 }
        let cpu = 0.14 + 0.22 * wave(37) + 0.10 * wave(11, 1)
        let cores = (0..<10).map { min(1, max(0.02, cpu + 0.22 * (wave(9 + Double($0) * 1.7, Double($0)) - 0.5))) }
        let gb = 1_073_741_824.0
        func bytes(_ v: Double) -> UInt64 { UInt64(v * gb) }
        let app = 9.2 + 1.4 * wave(90)
        return LocalSnapshot(
            timestamp: now,
            cpu: .value(CPUSample(total: cpu, user: cpu * 0.7, system: cpu * 0.3, perCore: cores)),
            memory: .value(MemorySample(total: bytes(24), appMemory: bytes(app), wired: bytes(2.6), compressed: bytes(1.1), cachedFiles: bytes(5.4), free: bytes(24 - app - 9.1),
                                            pressure: .normal, pressureLevel: 0.62, swapUsed: bytes(0.2), swapTotal: bytes(2))),
            disk: .value(DiskSample(total: 994_000_000_000, available: 412_000_000_000, readBytesPerSecond: options.diskActivity ? .value(2.4e6 * wave(13)) : .unavailable(.disabledByUser),
                                        writeBytesPerSecond: options.diskActivity ? .value(5.1e6 * wave(17, 2)) : .unavailable(.disabledByUser))),
            battery: .value(BatterySample(level: 0.78, state: .discharging, minutesRemaining: 412, cycleCount: 96, healthFraction: 0.97, condition: "Normal", temperatureCelsius: 31.2, batteryPowerWatts: 9.4)),
            network: options.network ? .value(ThroughputSample(bytesInPerSecond: 1.8e6 * wave(19), bytesOutPerSecond: 2.6e5 * wave(23, 1))) : .unavailable(.disabledByUser),
            system: SystemSample(uptime: 86_400 * 3 + 7_200, thermal: .nominal, lowPowerMode: false, chipName: L("Simulated Mac"), logicalCores: 10, performanceCores: 6, efficiencyCores: 4))
    }
}
