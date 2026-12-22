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

    private static let orionBaseline = UUID(uuidString: "5E3D0000-0000-4000-8000-000000000001")!

    /// Three fictional projects at different stages: one in full swing, one being written up, one gone quiet.
    public static func researchProjects(now: Date) -> [ResearchProject] {
        func ago(_ days: Double) -> Date { now.addingTimeInterval(-86_400 * days) }
        return [
            ResearchProject(name: "Project Orion", question: L("Can sparse attention halve the cost of long-context training without losing accuracy?"),
                            stage: .experimenting, createdAt: ago(41),
                            todos: [
                                ResearchTodo(title: L("Repeat the best run with three seeds"), due: date(now, days: 0), createdAt: ago(2)),
                                ResearchTodo(title: L("Plot accuracy against window size"), due: date(now, days: 2), createdAt: ago(3)),
                                ResearchTodo(title: L("Ask Lin about the evaluation set"), createdAt: ago(1)),
                                ResearchTodo(title: L("Group meeting talk"), due: date(now, days: 9), isMilestone: true, createdAt: ago(20)),
                                ResearchTodo(title: L("Paper deadline"), due: date(now, days: 38), isMilestone: true, createdAt: ago(40)),
                                ResearchTodo(title: L("Fix the data loader seed"), createdAt: ago(9), doneAt: ago(4)),
                            ],
                            notes: [
                                ResearchNote(date: ago(3), text: L("A window of 512 matches dense attention at 58% of the training time. This is the main result."), isKey: true),
                                ResearchNote(date: ago(12), text: L("The 128 window forgets entities mentioned early in the document; worth a figure.")),
                            ],
                            links: [ResearchLink(title: L("Draft"), target: "https://example.com/orion/draft"), ResearchLink(title: L("Code"), target: "https://example.com/orion/code")],
                            goal: ResearchGoal(metric: "val_loss", higherIsBetter: false), baselineID: orionBaseline),
            ResearchProject(name: "Project Lyra", question: L("How small can a tokenizer be and still serve many languages?"), stage: .writing, createdAt: ago(96),
                            todos: [
                                ResearchTodo(title: L("Rewrite the introduction"), due: date(now, days: 1), createdAt: ago(5)),
                                ResearchTodo(title: L("Submit the camera-ready version"), due: date(now, days: 6), isMilestone: true, createdAt: ago(30)),
                            ],
                            notes: [ResearchNote(date: ago(2), text: L("Below 32k entries the gain in speed no longer pays for the longer sequences."), isKey: true)]),
            ResearchProject(name: "Project Vega", question: L("Does deduplication hurt rare topics?"), stage: .idea, createdAt: ago(35),
                            notes: [ResearchNote(date: ago(22), text: L("Compare topic coverage before and after deduplication."))]),
        ]
    }

    public static func research(now: Date) -> [ResearchTask] {
        func ago(_ days: Double) -> Date { now.addingTimeInterval(-86_400 * days) }
        func pairs(_ list: KeyValuePairs<String, String>) -> [ResearchMetric] { list.map { ResearchMetric(name: $0.key, value: $0.value) } }
        return [
            ResearchTask(id: orionBaseline, name: "Dense baseline", project: "Project Orion", serverID: SimulatedFleet.alphaID, gpuIndices: [0, 1, 2, 3], status: .completed,
                         createdAt: ago(16), startedAt: ago(15.9), endedAt: ago(14.6), resultSummary: L("Reference for everything else. Stable over the last 20k steps."),
                         metrics: pairs(["val_loss": "1.842", "acc": "0.713", "hours": "31"]), tags: ["baseline"],
                         params: pairs(["attention": "dense", "window": "full", "lr": "3e-4"]), verdict: .confirmed),
            ResearchTask(name: "Sparse · window 128", project: "Project Orion", serverID: SimulatedFleet.alphaID, gpuIndices: [0, 1], status: .completed,
                         createdAt: ago(13), startedAt: ago(12.9), endedAt: ago(12.2), resultSummary: L("Fast, but accuracy drops on long documents."),
                         metrics: pairs(["val_loss": "1.968", "acc": "0.684", "hours": "14"]), purpose: L("Find the smallest window that still works."),
                         params: pairs(["attention": "sparse", "window": "128", "lr": "3e-4"]), verdict: .rejected),
            ResearchTask(name: "Sparse · window 512", project: "Project Orion", serverID: SimulatedFleet.alphaID, gpuIndices: [0, 1], status: .completed,
                         createdAt: ago(5), startedAt: ago(4.9), endedAt: ago(3.8), resultSummary: L("On par with the dense baseline at 58% of the time."),
                         metrics: pairs(["val_loss": "1.836", "acc": "0.716", "hours": "18"]),
                         params: pairs(["attention": "sparse", "window": "512", "lr": "3e-4"]), verdict: .confirmed),
            ResearchTask(name: "Sparse · window 256", project: "Project Orion", serverID: SimulatedFleet.betaID, gpuIndices: [1], status: .completed,
                         createdAt: ago(2.4), startedAt: ago(2.3), endedAt: ago(1.2),
                         metrics: pairs(["val_loss": "1.871", "acc": "0.705", "hours": "16"]),
                         params: pairs(["attention": "sparse", "window": "256", "lr": "3e-4"])),
            ResearchTask(name: "Sparse · window 512, lr 1e-3", project: "Project Orion", serverID: SimulatedFleet.alphaID, gpuIndices: [0, 1, 2, 3], status: .running,
                         createdAt: ago(0.4), startedAt: ago(0.31), expectedDuration: 3_600 * 10,
                         notes: L("Fictional experiment. Cosine schedule, warmup 2k steps."), logSource: .remoteReference("/data/runs/orion/w512-lr1e-3/train.log"),
                         metrics: pairs(["val_loss": "1.902"]), purpose: L("Does a higher learning rate close the remaining gap?"),
                         params: pairs(["attention": "sparse", "window": "512", "lr": "1e-3"])),
            ResearchTask(name: "Ablation · no augmentation", project: "Project Orion", serverID: SimulatedFleet.betaID, gpuIndices: [0], status: .running,
                         createdAt: now.addingTimeInterval(-3_600 * 3), startedAt: now.addingTimeInterval(-3_600 * 2.9), expectedDuration: 3_600 * 3 + 240,
                         notes: L("Finishes shortly after launch to exercise completion notifications."),
                         params: pairs(["attention": "sparse", "window": "512", "lr": "3e-4", "augment": "off"])),
            ResearchTask(name: "Distillation trial", project: "Project Orion", serverID: SimulatedFleet.betaID, gpuIndices: [1], status: .failed,
                         createdAt: ago(8), startedAt: ago(7.9), endedAt: ago(7.8), resultSummary: L("Simulated out-of-memory at step 1.2k.")),
            ResearchTask(name: "Tokenizer 32k", project: "Project Lyra", serverID: SimulatedFleet.gammaID, gpuIndices: [0, 1, 2, 3, 4, 5, 6, 7], status: .completed,
                         createdAt: ago(20), startedAt: ago(19.8), endedAt: ago(16.1), resultSummary: L("Converged; checkpoint archived."), metrics: pairs(["ppl": "7.91"]),
                         params: pairs(["vocab": "32k"]), verdict: .confirmed),
            ResearchTask(name: "Tokenizer 16k", project: "Project Lyra", serverID: SimulatedFleet.gammaID, gpuIndices: [0, 1, 2, 3], status: .completed,
                         createdAt: ago(12), startedAt: ago(11.8), endedAt: ago(9.5), resultSummary: L("Sequences grow by a third; no net gain."), metrics: pairs(["ppl": "8.34"]),
                         params: pairs(["vocab": "16k"]), verdict: .rejected),
            ResearchTask(name: "Long-context eval", project: "Project Lyra", serverID: SimulatedFleet.gammaID, gpuIndices: [0, 1, 2, 3, 4, 5, 6, 7], status: .queued,
                         createdAt: now.addingTimeInterval(-1_800), expectedDuration: 3_600 * 5),
            ResearchTask(name: "Data cleaning pass", project: "Project Vega", status: .completed, createdAt: ago(24),
                         startedAt: ago(23.9), endedAt: ago(23.6), resultSummary: L("Removed 3.1% duplicates."), verdict: .unclear),
        ]
    }
}
