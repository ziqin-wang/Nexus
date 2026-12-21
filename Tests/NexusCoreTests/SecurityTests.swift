import Foundation
import Testing
@testable import NexusCore

@Suite("Input validation & command-injection protection")
struct ValidationTests {
    @Test(arguments: ["example.com", "alpha.nexus.test", "192.0.2.1", "2001:db8::1", "[2001:db8::1]", "a-b.c-d.example"])
    func validHosts(_ host: String) throws {
        _ = try InputValidator.host(host)
    }

    @Test(arguments: ["", "-oProxyCommand=evil", "host;rm -rf /", "a b", "$(whoami)", "`id`", "999.1.1.1", "a..b", "-host", "host\nname", "x|y", "h'ost", "\"h\""])
    func rejectedHosts(_ host: String) {
        #expect(throws: ValidationError.self) { try InputValidator.host(host) }
    }

    @Test func usernamesAndPorts() throws {
        #expect(try InputValidator.username("research_er.01") == "research_er.01")
        for bad in ["-l", "a b", "root;id", "", "名字", "$(x)"] {
            #expect(throws: ValidationError.self) { try InputValidator.username(bad) }
        }
        #expect(throws: ValidationError.self) { try InputValidator.port(0) }
        #expect(throws: ValidationError.self) { try InputValidator.port(70_000) }
        #expect(try InputValidator.port("2222") == 2_222)
    }

    @Test func paths() throws {
        _ = try InputValidator.filePath("/Users/example/.ssh/id with space")
        for bad in ["relative/key", "/a/../etc/passwd", "/a\nb", ""] {
            #expect(throws: ValidationError.self) { try InputValidator.filePath(bad) }
        }
    }

    @Test func urls() throws {
        _ = try InputValidator.httpURL("https://service.example/health?x=1")
        for bad in ["file:///etc/passwd", "javascript:alert(1)", "https://user:pw@host.example/", "https://bad host/", "ftp://x.example", "https:///nohost"] {
            #expect(throws: ValidationError.self) { try InputValidator.httpURL(bad) }
        }
    }

    @Test func shellQuoting() {
        #expect(ShellQuote.single("it's") == "'it'\\''s'")
        #expect(ShellQuote.display("plain-token_1.2") == "plain-token_1.2")
        #expect(ShellQuote.display("a b") == "'a b'")
        #expect(ShellQuote.display("$(rm -rf /)") == "'$(rm -rf /)'")
    }
}

@Suite("SSH command construction")
struct SSHCommandTests {
    @Test func argumentVector() throws {
        let host = SSHHost(name: "N", host: "alpha.nexus.test", port: 2222, username: "user", identityFile: "/Users/x/My Keys/id")
        let args = try SSHCommandBuilder.arguments(for: host)
        #expect(args == ["-p", "2222", "-l", "user", "-i", "/Users/x/My Keys/id", "-o", "IdentitiesOnly=yes", "--", "alpha.nexus.test"])
        #expect(try SSHCommandBuilder.displayCommand(for: host) == "ssh -p 2222 -l user -i '/Users/x/My Keys/id' -o IdentitiesOnly=yes -- alpha.nexus.test")
    }

    @Test func launchRequests() throws {
        let simple = SSHHost(name: "N", host: "2001:db8::42", username: "u")
        guard case .url(let url) = try SSHCommandBuilder.launchRequest(for: simple) else { Issue.record("expected URL"); return }
        let accepted: Set<String> = ["ssh://u@%5B2001:db8::42%5D:22", "ssh://u@[2001:db8::42]:22"]
        #expect(accepted.contains(url.absoluteString))
        let keyed = SSHHost(name: "N", host: "h.example", username: "u", identityFile: "/k/it's")
        guard case .script(let s) = try SSHCommandBuilder.launchRequest(for: keyed) else { Issue.record("expected script"); return }
        #expect(s.contains("exec /usr/bin/ssh '-p' '22' '-l' 'u' '-i' '/k/it'\\''s'"))
    }

    @Test func injectionIsRejectedBeforeLaunch() {
        let evil = SSHHost(name: "N", host: "x.example;touch /tmp/pwned", username: "u")
        #expect(throws: ValidationError.self) { try SSHCommandBuilder.arguments(for: evil) }
        let evilUser = SSHHost(name: "N", host: "x.example", username: "-oProxyCommand=sh")
        #expect(throws: ValidationError.self) { try SSHCommandBuilder.launchRequest(for: evilUser) }
    }

    @Test func monitoringInvocationIsLockedDown() throws {
        let s = ServerConfig(name: "S", host: "alpha.nexus.test", port: 22, username: "r", auth: .identityFile(path: "/k/id"))
        let args = try SSHInvocation.monitoringArguments(server: s, knownHostsPath: "/data/NEXUS Live/known_hosts")
        #expect(Array(args.prefix(2)) == ["-F", "none"], "never reads ssh_config")
        #expect(args.contains("BatchMode=yes"))
        #expect(args.contains("UserKnownHostsFile=\"/data/NEXUS Live/known_hosts\""))
        #expect(args.contains("GlobalKnownHostsFile=/dev/null"))
        #expect(args.contains("ClearAllForwardings=yes"))
        let dash = try #require(args.firstIndex(of: "--"))
        #expect(args[dash + 1] == "alpha.nexus.test")
        #expect(args.count == dash + 3, "host followed only by the fixed remote command")
        #expect(args.last == RemoteQuery.remoteCommand(includeGPU: true, includeProcesses: false))
    }

    @Test func remoteScriptIsReadOnlyAllowList() {
        let script = RemoteQuery.script(includeGPU: true, includeProcesses: true)
        #expect(!script.contains("'"))
        let forbidden = ["rm ", "kill", "sudo", "reboot", "shutdown", ">", "curl", "wget", "chmod", "mv ", "cp ", "dd ", "tee", "eval"]
        for f in forbidden where !(f == ">" && script.contains("2>&1")) {
            #expect(!script.replacingOccurrences(of: ">/dev/null", with: "").replacingOccurrences(of: "2>&1", with: "").contains(f), "forbidden token \(f)")
        }
        let keywords: Set<String> = ["if", "then", "else", "fi", ""]
        var programs: [String] = []
        for statement in script.split(separator: ";") {
            let words = statement.split(separator: " ").map(String.init)
            guard let first = words.first, !keywords.contains(first) else {
                if let next = statement.split(separator: " ").dropFirst().first { programs.append(String(next)) }
                continue
            }
            programs.append(first)
        }
        for p in programs {
            #expect(RemoteQuery.allowedPrograms.contains(p) || p.hasPrefix("LC_ALL"), "unexpected program \(p)")
        }
    }
}

@Suite("Live access is off by default")
@MainActor
struct DefaultOffTests {
    @Test func defaultsAreSafe() {
        let s = AppSettings()
        #expect(s.mode == .simulation)
        #expect(s.notifications.systemNotifications == false)
        #expect(s.privacy.exportIncludesConnectionDetails == false)
        #expect(ServerConfig(name: "x", host: "h", username: "u").monitoringEnabled == false)
        #expect(s.network.qualityChecks == false && s.network.targets.isEmpty && s.network.notifyProblems == false)
    }

    @Test func liveModeNeverRestoredWithoutConfirmation() throws {
        let json = #"{"mode":"live"}"#.data(using: .utf8)!
        let s = try JSONFileStore.decoder().decode(AppSettings.self, from: json)
        #expect(s.mode == .simulation)
    }

    @Test func gateDeniesEverythingInSimulation() {
        let gate = LiveAccessGate()
        for c in LiveCapability.allCases {
            #expect(throws: LiveAccessDenied.self) { try gate.authorize(c) }
        }
        gate.setMode(.live)
        #expect(throws: Never.self) { try gate.authorize(.networkProbes) }
    }

    @Test func sshProviderNeverRunsInSimulation() async {
        let runner = RecordingRunner()
        let provider = SSHServerProvider(gate: LiveAccessGate(mode: .simulation), runner: runner, knownHostsPath: "/tmp/kh")
        await #expect(throws: LiveAccessDenied.self) {
            _ = try await provider.collect(ServerConfig(name: "S", host: "alpha.nexus.test", username: "r"))
        }
        #expect(runner.calls.value.isEmpty, "no process may be launched")
    }

    @Test func liveQualityProberRefusesUntilTurnedOn() async {
        let prober = LiveQualityProber()
        let plan = QualityPlan(router: NetworkAddress("192.0.2.1"), targets: [QualityTarget(host: "192.0.2.2")], epoch: 0, at: .now, snapshot: NetworkSnapshot(mode: .live))
        let result = await prober.measure(plan)
        #expect(result.router == .failed && result.targets == [.failed])
        #expect(prober.gate.attemptCount(.networkProbes) == 1)
    }

    @Test func terminalLaunchIsSimulated() throws {
        let dir = makeTempDirectory()
        let launcher = RecordingTerminalLauncher()
        let store = SSHStore(files: JSONFileStore(directory: dir), writer: DocumentWriter(), gate: LiveAccessGate(mode: .simulation), launcher: launcher)
        try store.upsert(SSHHost(name: "N", host: "alpha.nexus.test", username: "u"))
        let outcome = store.connect(store.hosts[0].id)
        guard case .simulated(let cmd) = outcome else { Issue.record("expected simulated outcome"); return }
        #expect(cmd.hasPrefix("ssh "))
        #expect(launcher.requests.isEmpty)
    }

    @Test func simulationContainerMakesNoLiveAttempts() async throws {
        let dir = makeTempDirectory()
        let container = AppContainer(directory: DataDirectory(root: dir), secrets: InMemorySecretStore(), inMemoryHistory: true)
        await container.start()
        #expect(container.workspace.servers.provider.isSimulated)
        #expect(container.workspace.network.isSimulated && container.workspace.network.quality.isSimulated)
        await container.workspace.network.quality.runRound()
        for s in container.workspace.servers.servers { await container.workspace.servers.poll(s.id) }
        for c in LiveCapability.allCases { #expect(container.gate.attemptCount(c) == 0) }
        await container.shutdown()
    }

    @Test func liveModeRequiresConfirmation() async throws {
        let dir = makeTempDirectory()
        let container = AppContainer(directory: DataDirectory(root: dir), secrets: InMemorySecretStore(), inMemoryHistory: true)
        await container.start()
        await #expect(throws: LiveAccessDenied.self) { try await container.switchMode(to: .live, confirmed: false) }
        try await container.switchMode(to: .live, confirmed: true)
        #expect(container.mode == .live)
        #expect(container.workspace.servers.servers.isEmpty, "Live workspace starts empty; no demo data leaks in")
        #expect(!container.workspace.servers.provider.isSimulated)
        #expect(!container.workspace.network.quality.isSimulated && !container.workspace.network.quality.isOn,
                "real quality checks stay off until the user confirms targets")
        await container.shutdown()
    }
}

@Suite("Fictional data only")
struct FictionalDataTests {
    static func isReserved(_ host: String) -> Bool {
        host.hasSuffix(".test") || host.hasPrefix("192.0.2.") || host.hasPrefix("198.51.100.") || host.hasPrefix("203.0.113.") || host.lowercased().hasPrefix("2001:db8:")
    }

    @Test func seedHostsAreReserved() {
        let now = Date()
        for s in SeedData.servers(now: now) { #expect(Self.isReserved(s.host), "\(s.host)") }
        for h in SeedData.sshHosts(now: now) {
            #expect(Self.isReserved(h.host), "\(h.host)")
            if let key = h.identityFile { #expect(key.hasPrefix("/Users/example/")) }
        }
        for t in QualityTarget.suggested { #expect(t.isAddress, "suggested references need no name lookup") }
        #expect(Set(SeedData.servers(now: now).map(\.name)) == ["Server Alpha", "Server Beta", "Server Gamma"])
    }
}

@Suite("Export redaction & import sanitising")
struct ExportTests {
    func bundle() -> ConfigBundle {
        ConfigBundle(exportedAt: Date(timeIntervalSince1970: 0), includesConnectionDetails: true,
                     servers: [ServerConfig(name: "S", host: "secret-host.example", username: "alice", auth: .identityFile(path: "/Users/alice/.ssh/id"), monitoringEnabled: true)],
                     sshHosts: [SSHHost(name: "H", host: "secret-host.example", username: "alice", identityFile: "/Users/alice/.ssh/id")],
                     subscriptions: [], research: [ResearchTask(name: "T", project: "P", logSource: .localFile(path: "/Users/alice/run.log"))], aiRecords: [], aiQuotas: [])
    }

    @Test func redactedExportContainsNoConnectionDetails() throws {
        let data = try ConfigBundle.encoder().encode(bundle().redactingConnectionDetails())
        let text = String(decoding: data, as: UTF8.self)
        for secret in ["secret-host", "alice", "/Users/"] { #expect(!text.contains(secret), "leaked \(secret)") }
        let decoded = try ConfigBundle.decoder().decode(ConfigBundle.self, from: data)
        #expect(decoded.servers[0].monitoringEnabled == false)
    }

    @Test func importArrivesSwitchedOff() {
        let b = bundle().sanitizedForImport()
        #expect(b.servers.allSatisfy { !$0.monitoringEnabled })
    }

    @Test func bundlesFromBeforeTheRedesignStillImport() throws {
        var json = try JSONSerialization.jsonObject(with: ConfigBundle.encoder().encode(bundle())) as! [String: Any]
        json["topology"] = ["name": "t", "nodes": [], "edges": []]
        json["probes"] = [["name": "old check"]]
        let data = try JSONSerialization.data(withJSONObject: json)
        let decoded = try ConfigBundle.decoder().decode(ConfigBundle.self, from: data)
        #expect(decoded.servers.count == 1)
    }
}
