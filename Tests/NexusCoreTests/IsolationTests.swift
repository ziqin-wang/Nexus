import Foundation
import Testing

@testable import NexusCore

@MainActor @Suite struct IsolationTests {
    /// Development copies must not be able to reach anything real, whatever their settings say.
    @Test func isolatedRunsKnowNothingReal() async throws {
        let container = AppContainer(directory: DataDirectory(root: makeTempDirectory()), secrets: InMemorySecretStore(),
                                     localProvider: { Issue.record("the real sampler was built"); return SimulatedLocalMetrics() }(), inMemoryHistory: true, isolated: true)
        #expect(container.mode == .simulation)
        await #expect(throws: LiveAccessDenied.self) { try await container.switchMode(to: .live, confirmed: true) }
        #expect(container.mode == .simulation && container.workspace.network.isSimulated)
        let snapshot = await SimulatedLocalMetrics().sample(options: LocalSamplingOptions())
        #expect((0...1).contains(snapshot.cpu.value?.total ?? 2) && snapshot.memory.value.map { $0.used < $0.total } == true)
    }
}
