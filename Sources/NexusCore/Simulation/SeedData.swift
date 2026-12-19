import Foundation

/// Fictional content for the Simulation workspace. Every host uses the reserved `.test`
/// TLD or RFC 5737 / RFC 3849 documentation addresses, so nothing here can reach a real system.
public enum SeedData {
    public static func servers(now: Date) -> [ServerConfig] {
        [
            ServerConfig(id: SimulatedFleet.alphaID, name: "Server Alpha", host: "alpha.nexus.test", username: "researcher", pollInterval: 10,
                         tags: ["training", "a100"], monitoringEnabled: true, allowProcessList: true, notes: L("Simulated 4× GPU training node."), createdAt: now.addingTimeInterval(-86_400 * 40)),
            ServerConfig(id: SimulatedFleet.betaID, name: "Server Beta", host: "beta.nexus.test", username: "researcher", pollInterval: 10,
                         tags: ["inference"], monitoringEnabled: true, allowProcessList: true, gpuIdleMinutes: 2, notes: L("Simulated 2× GPU node; GPU 1 is idle."), createdAt: now.addingTimeInterval(-86_400 * 21)),
            ServerConfig(id: SimulatedFleet.gammaID, name: "Server Gamma", host: "gamma.nexus.test", port: 2222, username: "researcher", pollInterval: 10,
                         tags: ["h100", "shared"], monitoringEnabled: true, allowProcessList: false, gpuMemoryAlertThreshold: 0.93,
                         notes: L("Simulated 8× GPU node with a periodic outage."), createdAt: now.addingTimeInterval(-86_400 * 9)),
        ]
    }

    public static func sshHosts(now: Date) -> [SSHHost] {
        [
            SSHHost(name: "Server Alpha", host: "alpha.nexus.test", username: "researcher", group: "Compute", tags: ["gpu"], isFavorite: true,
                    lastConnectedAt: now.addingTimeInterval(-3_600 * 2), connectCount: 41),
            SSHHost(name: "Server Beta", host: "beta.nexus.test", username: "researcher", group: "Compute", tags: ["gpu"],
                    lastConnectedAt: now.addingTimeInterval(-86_400), connectCount: 12),
            SSHHost(name: "Server Gamma", host: "gamma.nexus.test", port: 2222, username: "researcher", identityFile: "/Users/example/.ssh/id_example",
                    group: "Compute", tags: ["gpu", "shared"], isFavorite: true, lastConnectedAt: now.addingTimeInterval(-600), connectCount: 87),
            SSHHost(name: "Node C", host: "198.51.100.30", username: "ops", group: "Network", tags: ["relay"], connectCount: 3),
            SSHHost(name: "Lab Workstation", host: "2001:db8::42", port: 22, username: "student", group: "Lab", notes: L("Fictional IPv6 host.")),
        ]
    }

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

    public static func subscriptions(now: Date) -> [Subscription] {
        let cal = Calendar.current
        func months(_ m: Int) -> Date { cal.date(byAdding: .month, value: m, to: cal.startOfDay(for: now)) ?? now }
        return [
            Subscription(name: "Cloud Notebook Pro", symbol: "book.closed", tint: .blue, plan: "Pro", price: 20, currency: "USD", cycle: .monthly, category: "AI & Research",
                         startDate: months(-14), nextRenewal: date(now, days: 2), paymentNote: L("Card ending •• 00 (fictional)"), reminderDays: [3, 1],
                         priceHistory: [PricePoint(date: months(-14), amount: 16), PricePoint(date: months(-5), amount: 20)]),
            Subscription(name: "Code Assistant", symbol: "chevron.left.forwardslash.chevron.right", tint: .violet, plan: "Individual", price: 10, currency: "USD", cycle: .monthly,
                         category: "Development", startDate: months(-20), nextRenewal: date(now, days: 9)),
            Subscription(name: "Vector Design Suite", symbol: "paintbrush.pointed", tint: .magenta, plan: "Annual", price: 699, currency: "CNY", cycle: .yearly,
                         category: "Design", startDate: months(-11), nextRenewal: date(now, days: 24), reminderDays: [14, 3]),
            Subscription(name: "Object Storage", symbol: "externaldrive.connected.to.line.below", tint: .aqua, plan: "2 TB", price: 9.99, currency: "USD", cycle: .monthly,
                         category: "Infrastructure", startDate: months(-30), nextRenewal: date(now, days: 15),
                         priceHistory: [PricePoint(date: months(-30), amount: 7.99), PricePoint(date: months(-12), amount: 9.99)]),
            Subscription(name: "Reference Manager", symbol: "books.vertical", tint: .green, plan: "Scholar", price: 30, currency: "EUR", cycle: .yearly,
                         category: "AI & Research", startDate: months(-6), nextRenewal: months(6)),
            Subscription(name: "VPS Hosting", symbol: "server.rack", tint: .orange, plan: "4 vCPU", price: 48, currency: "USD", cycle: .quarterly,
                         category: "Infrastructure", startDate: months(-9), nextRenewal: date(now, days: 33), paymentNote: L("Fictional provider")),
            Subscription(name: "Music Streaming", symbol: "music.note", tint: .red, plan: "Student", price: 5, currency: "CNY", cycle: .monthly,
                         category: "Personal", startDate: months(-26), nextRenewal: date(now, days: 5), autoRenew: true),
            Subscription(name: "Domain Name", symbol: "globe", tint: .yellow, plan: "1 domain", price: 72, currency: "CNY", cycle: .yearly,
                         category: "Infrastructure", startDate: months(-23), nextRenewal: date(now, days: 41), autoRenew: false, reminderDays: [30, 7]),
        ]
    }

    public static let aiTools = ["Assistant A", "Assistant B", "Code Model C"]

    public static func aiRecords(now: Date) -> [AIUsageRecord] {
        let cal = Calendar.current
        var records: [AIUsageRecord] = []
        for d in 0..<42 {
            let day = date(now, days: -d)
            let weekday = cal.component(.weekday, from: day)
            let weekend = weekday == 1 || weekday == 7
            for (i, tool) in aiTools.enumerated() {
                let seed = Noise.seed(tool)
                let base = [42_000.0, 18_000.0, 95_000.0][i] * (weekend ? 0.35 : 1)
                let v = base * (0.55 + Noise.fractal(seed, Double(d) / 3) * 0.9)
                guard v > 2_500 else { continue }
                let provenance: DataProvenance = .simulated
                records.append(AIUsageRecord(tool: tool, date: day.addingTimeInterval(3_600 * 14), requests: Int(v / [900.0, 1_100.0, 2_400.0][i]),
                                             inputTokens: Int(v * 0.72), outputTokens: Int(v * 0.28), activeMinutes: (v / 1_400).rounded(),
                                             provenance: provenance))
            }
        }
        return records
    }

    public static func aiQuotas(now: Date) -> [AIQuota] {
        [
            AIQuota(tool: "Assistant A", label: L("Messages per 5-hour window"), unit: L("messages"), limit: 45, used: nil, provenance: .simulated,
                    reset: .daily(hour: 3, minute: 0), note: L("Limit entered by you; usage unknown.")),
            AIQuota(tool: "Code Model C", label: L("Monthly premium requests"), unit: L("requests"), limit: 300, used: 182, provenance: .simulated,
                    reset: .monthly(day: 1), updatedAt: now.addingTimeInterval(-7_200)),
            AIQuota(tool: "Assistant B", label: L("Weekly usage"), unit: L("hours"), limit: nil, used: 6.5, provenance: .simulated,
                    reset: .weekly(weekday: 2, hour: 9)),
        ]
    }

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
