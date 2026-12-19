import Foundation
import Testing
@testable import NexusCore

/// Fresh private directory under the system temp folder; never touches real app data.
func makeTempDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("nexus-tests-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func posixPermissions(_ url: URL) -> Int? {
    (try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
}

/// Server provider that replays scripted outcomes. Records how often it was called.
final class ScriptedServerProvider: ServerMetricsProvider, @unchecked Sendable {
    enum Step { case ok(ServerSnapshot), fail(ServerCollectionError) }
    private let steps = LockedValue<[Step]>([])
    private let calls = LockedValue(0)
    let isSimulated = true

    func push(_ s: Step...) { steps.withLock { $0.append(contentsOf: s) } }
    var callCount: Int { calls.value }

    func collect(_ server: ServerConfig) async throws -> ServerSnapshot {
        calls.withLock { $0 += 1 }
        let step: Step? = steps.withLock { $0.isEmpty ? nil : $0.removeFirst() }
        switch step {
        case .ok(let s): return s
        case .fail(let e): throw e
        case nil: throw ServerCollectionError.timeout
        }
    }
}

final class RecordingRunner: CommandRunner, @unchecked Sendable {
    let calls = LockedValue<[[String]]>([])
    func run(executable: String, arguments: [String], timeout: Double) async throws -> ProcessOutput {
        calls.withLock { $0.append(arguments) }
        return ProcessOutput(status: 0, stdout: "", stderr: "")
    }
}

@MainActor
final class EventSink {
    var items: [EventDraft] = []
}

@MainActor
func collectEvents() -> (sink: @MainActor (EventDraft) -> Void, drafts: @MainActor () -> [EventDraft]) {
    let box = EventSink()
    return ({ box.items.append($0) }, { box.items })
}

func snapshot(at date: Date, cpu: Double = 0.5, gpus: [GPUStat] = []) -> ServerSnapshot {
    ServerSnapshot(timestamp: date, cpuModel: "Test CPU", cpuCores: 8, cpuUsage: cpu, memoryTotal: 100, memoryUsed: 50,
                   diskTotal: 100, diskUsed: 40, gpuAvailability: gpus.isEmpty ? .notDetected : .present, gpus: gpus)
}

func gpu(_ index: Int, util: Double, memUsed: Double = 1_000, memTotal: Double = 80_000) -> GPUStat {
    GPUStat(index: index, name: "Test GPU", utilization: util, memoryUsedMiB: memUsed, memoryTotalMiB: memTotal, temperatureC: 50, powerDrawW: 100, powerLimitW: 300)
}
