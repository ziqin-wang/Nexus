import Foundation
import Testing
@testable import NexusCore

@Suite("ssh_config import and Host names")
struct SSHConfigTests {
    /// Fictional fixture; never a real file.
    static let fixture = """
    # comment line
    User fallback-user

    Host lab-gpu lab-gpu-2
        HostName %h.example.test
        Port 2222
        IdentityFile ~/.ssh/id_lab
        IdentityFile ~/.ssh/second_key

    Host = "quoted-host"
        HostName=192.0.2.15
        user researcher

    Host behind-bastion
        HostName 10.0.0.7
        ProxyJump bastion.example.test

    Host direct
        HostName 198.51.100.9
        ProxyCommand none

    Match host lab-gpu
        User should-be-ignored

    Include ~/.ssh/config.d/*

    Host *.example.test !excluded.example.test
        User wildcard-user

    Host *
        Port 22
        User star-user
    """

    @Test func parsesConcreteAliasesOnly() {
        let r = SSHConfigParser.parse(Self.fixture, home: "/Users/example")
        #expect(r.entries.map(\.alias) == ["lab-gpu", "lab-gpu-2", "quoted-host", "behind-bastion", "direct"])
        #expect(r.skippedIncludes == 1)
    }

    @Test func firstValueWinsAndTokensExpand() throws {
        let r = SSHConfigParser.parse(Self.fixture, home: "/Users/example")
        let lab = try #require(r.entries.first { $0.alias == "lab-gpu" })
        #expect(lab.hostName == "lab-gpu.example.test")
        #expect(lab.port == 2222)
        #expect(lab.identityFile == "/Users/example/.ssh/id_lab", "first IdentityFile, ~ expanded")
        #expect(lab.user == "fallback-user", "global options precede Host blocks; Match blocks are ignored")
        let quoted = try #require(r.entries.first { $0.alias == "quoted-host" })
        #expect(quoted.hostName == "192.0.2.15" && quoted.user == "fallback-user" && quoted.port == 22)
    }

    @Test func jumpHostsAreFlaggedWithoutKeepingTheValue() throws {
        let r = SSHConfigParser.parse(Self.fixture, home: "/h")
        #expect(try #require(r.entries.first { $0.alias == "behind-bastion" }).usesJumpHost)
        #expect(try #require(r.entries.first { $0.alias == "direct" }).usesJumpHost == false, "ProxyCommand none is not a jump")
        let mirror = Mirror(reflecting: r.entries[0]).children.compactMap(\.label)
        #expect(!mirror.contains { $0.lowercased().contains("proxy") }, "proxy values are never stored")
    }

    @Test func globMatching() {
        #expect(SSHConfigParser.glob("*.example.test", "a.example.test"))
        #expect(SSHConfigParser.glob("lab-?", "lab-1"))
        #expect(!SSHConfigParser.glob("lab-?", "lab-10"))
        #expect(!SSHConfigParser.matches("excluded.example.test", ["*.example.test", "!excluded.example.test"]))
    }

    @Test func aliasesAndSnippets() throws {
        #expect(try InputValidator.sshAlias("gpu-node_1.lab") == "gpu-node_1.lab")
        for bad in ["-oProxyCommand=x", "a b", "x;y", "", "名字"] {
            #expect(throws: ValidationError.self) { try InputValidator.sshAlias(bad) }
        }
        #expect(InputValidator.suggestedAlias(from: "Server Alpha") == "server-alpha")
        let h = SSHHost(name: "Server Gamma", host: "gamma.nexus.test", port: 2222, username: "researcher", identityFile: "/Users/example/.ssh/id_example", alias: "gamma")
        #expect(SSHCommandBuilder.configSnippet(for: h) == """
        Host gamma
            HostName gamma.nexus.test
            User researcher
            Port 2222
            IdentityFile /Users/example/.ssh/id_example
            IdentitiesOnly yes
        """)
        var imported = h
        imported.connectViaAlias = true
        #expect(try SSHCommandBuilder.arguments(for: imported) == ["--", "gamma"])
        guard case .url(let url) = try SSHCommandBuilder.launchRequest(for: imported) else { Issue.record("expected URL"); return }
        #expect(url.absoluteString == "ssh://gamma")
    }
}

@Suite("Import gating and demo data")
@MainActor
struct ImportAndSeedTests {
    @Test func importIsRefusedInSimulationAndSkipsDuplicates() throws {
        let entries = [SSHConfigEntry(alias: "lab-gpu", hostName: "192.0.2.15", user: "r", port: 22), SSHConfigEntry(alias: "bad alias")]
        let sim = SSHStore(files: JSONFileStore(directory: makeTempDirectory()), writer: DocumentWriter(), gate: LiveAccessGate(mode: .simulation), launcher: nil)
        #expect(throws: LiveAccessDenied.self) { try sim.importEntries(entries, defaultUser: "u") }
        #expect(sim.hosts.isEmpty)

        let live = SSHStore(files: JSONFileStore(directory: makeTempDirectory()), writer: DocumentWriter(), gate: LiveAccessGate(mode: .live), launcher: nil)
        let first = try live.importEntries(entries, defaultUser: "u")
        #expect(first.added.map(\.configName) == ["lab-gpu"] && first.skipped == ["bad alias"])
        #expect(live.hosts[0].connectViaAlias == true && live.hosts[0].group == "SSH config")
        let second = try live.importEntries(entries, defaultUser: "u")
        #expect(second.added.isEmpty && second.skipped.contains("lab-gpu"))
    }

    @Test func freshSimulationHasNoInventedAIUsageOrSubscriptions() async {
        let container = AppContainer(directory: DataDirectory(root: makeTempDirectory()), secrets: InMemorySecretStore(), inMemoryHistory: true, isolated: true)
        await container.start()
        let w = container.workspace
        #expect(w.ai.records.isEmpty && w.ai.quotas.isEmpty)
        #expect(w.subscriptions.subscriptions.isEmpty)
        #expect(w.servers.servers.map { $0.sshAlias ?? "" }.sorted() == ["alpha", "beta", "gamma"])
        #expect(Set(w.ssh.hosts.map(\.configName)) == ["alpha", "beta", "gamma", "node-c", "lab-ws"])
        await container.shutdown()
    }

    @Test func legacySeedIsRemovedButUserEntriesStay() async throws {
        let root = makeTempDirectory()
        let ws = DataDirectory(root: root).workspace(.simulation)
        let files = JSONFileStore(directory: ws)
        let now = Date()
        let legacySub = Subscription(name: "Code Assistant", price: 10, currency: "USD", startDate: now, nextRenewal: now)
        let mine = Subscription(name: "My Editor", price: 10, currency: "USD", startDate: now, nextRenewal: now)
        try files.write(try files.encode([legacySub, mine]), "subscriptions.json")
        try files.write(try files.encode([AIUsageRecord(tool: "T", date: now, requests: 1, provenance: .simulated),
                                          AIUsageRecord(tool: "Mine", date: now, requests: 2, provenance: .manualEntry)]), "ai-usage.json")
        try files.write(try files.encode([SSHHost(name: "Server Alpha", host: "alpha.nexus.test", username: "researcher")]), "ssh-hosts.json")

        let container = AppContainer(directory: DataDirectory(root: root), secrets: InMemorySecretStore(), inMemoryHistory: true, isolated: true)
        await container.start()
        let w = container.workspace
        #expect(w.subscriptions.subscriptions.map(\.name) == ["My Editor"])
        #expect(w.ai.records.map(\.tool) == ["Mine"])
        #expect(w.ssh.hosts.first?.alias == "alpha")
        await container.shutdown()
        #expect(try files.load([String: Int].self, "seed-version.json") == ["version": SeedData.version])
    }

    @Test func helpReminderSettingDefaultsOn() throws {
        let s = try JSONFileStore.decoder().decode(AppSettings.self, from: Data("{}".utf8))
        #expect(s.aiHelpDismissed == false)
    }
}
