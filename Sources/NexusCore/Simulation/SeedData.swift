import Foundation

/// Fictional content for the Simulation workspace. Every host uses the reserved `.test`
/// TLD or RFC 5737 / RFC 3849 documentation addresses, so nothing here can reach a real system.
public enum SeedData {
    public static func servers(now: Date) -> [ServerConfig] {
        let list = [
            ServerConfig(id: SimulatedFleet.alphaID, name: "Server Alpha", host: "alpha.nexus.test", username: "researcher", pollInterval: 10,
                         tags: ["training", "a100"], monitoringEnabled: true, allowProcessList: true, notes: L("Simulated 4× GPU training node."), createdAt: now.addingTimeInterval(-86_400 * 40)),
            ServerConfig(id: SimulatedFleet.betaID, name: "Server Beta", host: "beta.nexus.test", username: "researcher", pollInterval: 10,
                         tags: ["inference"], monitoringEnabled: true, allowProcessList: true, gpuIdleMinutes: 2, notes: L("Simulated 2× GPU node; GPU 1 is idle."), createdAt: now.addingTimeInterval(-86_400 * 21)),
            ServerConfig(id: SimulatedFleet.gammaID, name: "Server Gamma", host: "gamma.nexus.test", port: 2222, username: "researcher", pollInterval: 10,
                         tags: ["h100", "shared"], monitoringEnabled: true, allowProcessList: false, gpuMemoryAlertThreshold: 0.93,
                         notes: L("Simulated 8× GPU node with a periodic outage."), createdAt: now.addingTimeInterval(-86_400 * 9)),
        ]
        return list.map { var s = $0; s.sshAlias = serverAliases[s.id]; return s }
    }

    public static func sshHosts(now: Date) -> [SSHHost] {
        [
            SSHHost(name: "Server Alpha", host: "alpha.nexus.test", username: "researcher", group: "Compute", tags: ["gpu"], isFavorite: true,
                    lastConnectedAt: now.addingTimeInterval(-3_600 * 2), connectCount: 41, alias: "alpha"),
            SSHHost(name: "Server Beta", host: "beta.nexus.test", username: "researcher", group: "Compute", tags: ["gpu"],
                    lastConnectedAt: now.addingTimeInterval(-86_400), connectCount: 12, alias: "beta"),
            SSHHost(name: "Server Gamma", host: "gamma.nexus.test", port: 2222, username: "researcher", identityFile: "/Users/example/.ssh/id_example",
                    group: "Compute", tags: ["gpu", "shared"], isFavorite: true, lastConnectedAt: now.addingTimeInterval(-600), connectCount: 87, alias: "gamma"),
            SSHHost(name: "Node C", host: "198.51.100.30", username: "ops", group: "Network", tags: ["relay"], connectCount: 3, alias: "node-c"),
            SSHHost(name: "Lab Workstation", host: "2001:db8::42", port: 22, username: "student", group: "Lab", notes: L("Fictional IPv6 host."), alias: "lab-ws"),
        ]
    }

    /// ssh_config `Host` names of the fictional machines. They exist only in Simulation mode
    /// and do not correspond to any entry in a real ssh_config.
    public static let serverAliases: [UUID: String] = [SimulatedFleet.alphaID: "alpha", SimulatedFleet.betaID: "beta", SimulatedFleet.gammaID: "gamma"]
    public static let hostAliases: [String: String] = [
        "alpha.nexus.test": "alpha", "beta.nexus.test": "beta", "gamma.nexus.test": "gamma", "198.51.100.30": "node-c", "2001:db8::42": "lab-ws",
    ]

    public static let nodeA = UUID(uuidString: "5E1A0000-0000-4000-8000-00000000000A")!
    public static let nodeB = UUID(uuidString: "5E1A0000-0000-4000-8000-00000000000B")!
    public static let nodeC = UUID(uuidString: "5E1A0000-0000-4000-8000-00000000000C")!
    public static let nodeD = UUID(uuidString: "5E1A0000-0000-4000-8000-00000000000D")!
    public static let nodeE = UUID(uuidString: "5E1A0000-0000-4000-8000-00000000000E")!

    public static func topology() -> TopologyDocument {
        let nodes = [
            TopologyNode(id: nodeA, name: "Node A", kind: .localDevice, tint: .blue, notes: L("Fictional origin device."), zone: "Local"),
            TopologyNode(id: nodeB, name: "Node B", kind: .networkService, tint: .aqua, notes: L("Fictional gateway service."), zone: "Edge"),
            TopologyNode(id: nodeC, name: "Node C", kind: .remoteHost, tint: .violet, notes: L("Fictional primary relay."), zone: "Transit"),
            TopologyNode(id: nodeE, name: "Node E", kind: .remoteHost, tint: .orange, notes: L("Fictional backup relay."), zone: "Transit"),
            TopologyNode(id: nodeD, name: "Node D", kind: .endpoint, tint: .green, notes: L("Fictional destination endpoint."), zone: "Destination"),
        ]
        let edges = [
            TopologyEdge(from: nodeA, to: nodeB, label: "uplink"),
            TopologyEdge(from: nodeB, to: nodeC, label: "primary"),
            TopologyEdge(from: nodeC, to: nodeD),
            TopologyEdge(from: nodeB, to: nodeE, label: "backup"),
            TopologyEdge(from: nodeE, to: nodeD),
        ]
        return TopologyLayout.apply(to: TopologyDocument(name: "Simulated topology", nodes: nodes, edges: edges))
    }

    public static func probes() -> [ProbeConfig] {
        [
            ProbeConfig(name: "Node B reachability", kind: .icmp, role: .reachability, scope: .node(nodeB), target: ProbeTarget(host: "192.0.2.20"),
                        ipFamily: .ipv4, interval: 15, timeout: 2, failureThreshold: 2, enabled: true),
            ProbeConfig(name: "Node B admin port", kind: .tcp, role: .service, scope: .node(nodeB), target: ProbeTarget(host: "192.0.2.20", port: 8443),
                        interval: 30, timeout: 3, expectations: [.latencyBelow(milliseconds: 250)], enabled: true),
            ProbeConfig(name: "Node C SSH port", kind: .tcp, role: .reachability, scope: .node(nodeC), target: ProbeTarget(host: "node-c.nexus.test", port: 22),
                        ipFamily: .ipv4, interval: 15, timeout: 3, expectations: [.latencyBelow(milliseconds: 150)], failureThreshold: 2, enabled: true),
            ProbeConfig(name: "Node C health API", kind: .http, role: .service, scope: .node(nodeC), target: ProbeTarget(host: "node-c.nexus.test", url: "https://node-c.nexus.test/health"),
                        interval: 30, timeout: 5, expectations: [.statusCodeIn([200]), .jsonField(path: "status", comparison: .equals, value: "ok")], enabled: true),
            ProbeConfig(name: "Node E reachability (IPv6)", kind: .icmp, role: .reachability, scope: .node(nodeE), target: ProbeTarget(host: "2001:db8::e"),
                        ipFamily: .ipv6, interval: 20, timeout: 2, failureThreshold: 2, enabled: true),
            ProbeConfig(name: "Node D name resolution", kind: .dns, role: .reachability, scope: .node(nodeD), target: ProbeTarget(host: "node-d.nexus.test"),
                        ipFamily: .ipv4, interval: 60, timeout: 3, expectations: [.resolves, .matchesBaseline(path: nil)], baseline: "192.0.2.40", enabled: true),
            ProbeConfig(name: "Node D service", kind: .http, role: .service, scope: .node(nodeD), target: ProbeTarget(host: "node-d.nexus.test", url: "https://node-d.nexus.test/status"),
                        interval: 30, timeout: 5, expectations: [.statusCodeIn([200, 204])], enabled: true),
            ProbeConfig(name: "Primary path A→B→C→D", kind: .http, role: .endToEnd, scope: .path([nodeA, nodeB, nodeC, nodeD]),
                        target: ProbeTarget(host: "node-d.nexus.test", url: "https://node-d.nexus.test/api/echo"), interval: 20, timeout: 5,
                        expectations: [.statusCodeIn([200]), .latencyBelow(milliseconds: 400), .matchesBaseline(path: "path.egress")],
                        failureThreshold: 2, baseline: "node-c", verifiesPath: true, enabled: true),
            ProbeConfig(name: "Backup path A→B→E→D", kind: .http, role: .endToEnd, scope: .path([nodeA, nodeB, nodeE, nodeD]),
                        target: ProbeTarget(host: "node-d.nexus.test", url: "https://node-d.nexus.test/api/ping"), interval: 30, timeout: 5,
                        expectations: [.statusCodeIn([200])], failureThreshold: 2, enabled: true),
        ]
    }

    private static func date(_ now: Date, days: Int, calendar: Calendar = .current) -> Date {
        calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: now)) ?? now
    }

    /// Version of the simulation seed. v2 stopped seeding AI usage and subscriptions:
    /// those modules hold personal records, so they start empty instead of showing invented numbers.
    public static let version = 2

    /// Name|currency|price of the subscriptions that v1 seeded, used to remove exactly those items
    /// from existing Simulation workspaces without touching anything the user entered.
    public static let legacySubscriptionSignatures: Set<String> = [
        "Cloud Notebook Pro|USD|20", "Code Assistant|USD|10", "Vector Design Suite|CNY|699", "Object Storage|USD|9.99",
        "Reference Manager|EUR|30", "VPS Hosting|USD|48", "Music Streaming|CNY|5", "Domain Name|CNY|72",
    ]

    public static func signature(_ s: Subscription) -> String { "\(s.name)|\(s.currency)|\(s.price)" }

    public static func research(now: Date) -> [ResearchTask] {
        [
            ResearchTask(name: "Baseline sweep · lr 3e-4", project: "Project Orion", serverID: SimulatedFleet.alphaID, gpuIndices: [0, 1, 2, 3], status: .running,
                         createdAt: now.addingTimeInterval(-3_600 * 9), startedAt: now.addingTimeInterval(-3_600 * 7.5), expectedDuration: 3_600 * 10,
                         notes: L("Fictional experiment. Cosine schedule, warmup 2k steps."), logSource: .remoteReference("/data/runs/orion/baseline/train.log"),
                         metrics: [ResearchMetric(name: "val_loss", value: "1.842"), ResearchMetric(name: "step", value: "41k")], tags: ["sweep"]),
            ResearchTask(name: "Ablation · no augmentation", project: "Project Orion", serverID: SimulatedFleet.betaID, gpuIndices: [0], status: .running,
                         createdAt: now.addingTimeInterval(-3_600 * 3), startedAt: now.addingTimeInterval(-3_600 * 2.9), expectedDuration: 3_600 * 3 + 240,
                         notes: L("Finishes shortly after launch to exercise completion notifications.")),
            ResearchTask(name: "Long-context eval", project: "Project Lyra", serverID: SimulatedFleet.gammaID, gpuIndices: [0, 1, 2, 3, 4, 5, 6, 7], status: .queued,
                         createdAt: now.addingTimeInterval(-1_800), expectedDuration: 3_600 * 5),
            ResearchTask(name: "Tokenizer study", project: "Project Lyra", status: .planned, createdAt: now.addingTimeInterval(-86_400),
                         notes: L("Needs a CPU node only.")),
            ResearchTask(name: "Pretrain stage 1", project: "Project Lyra", serverID: SimulatedFleet.gammaID, gpuIndices: [0, 1, 2, 3, 4, 5, 6, 7], status: .completed,
                         createdAt: now.addingTimeInterval(-86_400 * 6), startedAt: now.addingTimeInterval(-86_400 * 5.8), endedAt: now.addingTimeInterval(-86_400 * 2.1),
                         resultSummary: L("Converged; checkpoint archived."), metrics: [ResearchMetric(name: "ppl", value: "7.91")]),
            ResearchTask(name: "Distillation trial", project: "Project Orion", serverID: SimulatedFleet.betaID, gpuIndices: [1], status: .failed,
                         createdAt: now.addingTimeInterval(-86_400 * 2), startedAt: now.addingTimeInterval(-86_400 * 1.9), endedAt: now.addingTimeInterval(-86_400 * 1.7),
                         resultSummary: L("Simulated out-of-memory at step 1.2k.")),
            ResearchTask(name: "Data cleaning pass", project: "Project Vega", status: .completed, createdAt: now.addingTimeInterval(-86_400 * 4),
                         startedAt: now.addingTimeInterval(-86_400 * 3.9), endedAt: now.addingTimeInterval(-86_400 * 3.6), resultSummary: L("Removed 3.1% duplicates.")),
        ]
    }
}
