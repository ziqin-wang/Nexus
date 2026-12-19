import Foundation

public enum ServerCollectionError: Error, LocalizedError, Equatable, Sendable {
    case unreachable(String)
    case authentication
    case timeout
    case remoteFailure(String)
    case invalidConfiguration(String)

    public var text: LocalizedText {
        switch self {
        case .unreachable(let s): LocalizedText("Unreachable: %@", raw: s)
        case .authentication: LocalizedText("Authentication failed (check the SSH agent or identity file).")
        case .timeout: LocalizedText("Connection timed out.")
        case .remoteFailure(let s): LocalizedText("Remote query failed: %@", [.key(s)])
        case .invalidConfiguration(let s): LocalizedText("Invalid configuration: %@", raw: s)
        }
    }

    public var errorDescription: String? { text.resolved }
}

public protocol ServerMetricsProvider: Sendable {
    var isSimulated: Bool { get }
    func collect(_ server: ServerConfig) async throws -> ServerSnapshot
}

/// Builds the exact ssh argument vector used for monitoring. `-F none` keeps OpenSSH from
/// reading any ssh_config, host keys go to NEXUS's own known_hosts file, and every form of
/// forwarding or interactive prompting is disabled.
public enum SSHInvocation {
    public static let executable = "/usr/bin/ssh"

    public static func monitoringArguments(server: ServerConfig, knownHostsPath: String, connectTimeout: Int = 8) throws -> [String] {
        let s = try server.validated()
        guard !knownHostsPath.contains("\""), !InputValidator.hasControlCharacters(knownHostsPath) else {
            throw ServerCollectionError.invalidConfiguration("known_hosts path")
        }
        var args = [
            "-F", "none", "-T", "-x", "-a",
            "-o", "BatchMode=yes",
            "-o", "ConnectTimeout=\(connectTimeout)",
            "-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=2",
            "-o", "StrictHostKeyChecking=accept-new",
            "-o", "UserKnownHostsFile=\"\(knownHostsPath)\"",
            "-o", "GlobalKnownHostsFile=/dev/null",
            "-o", "PasswordAuthentication=no", "-o", "KbdInteractiveAuthentication=no",
            "-o", "ControlMaster=no", "-o", "ControlPath=none",
            "-o", "ClearAllForwardings=yes", "-o", "PermitLocalCommand=no",
            "-o", "LogLevel=ERROR",
            "-p", String(s.port), "-l", s.username,
        ]
        if case .identityFile(let path) = s.auth { args += ["-i", path, "-o", "IdentitiesOnly=yes"] }
        args += ["--", s.host, RemoteQuery.remoteCommand(includeGPU: s.collectGPU, includeProcesses: s.allowProcessList)]
        return args
    }

    static func classify(_ output: ProcessOutput) -> ServerCollectionError {
        let e = output.stderr.lowercased()
        if e.contains("permission denied") || e.contains("authentication") { return .authentication }
        if e.contains("timed out") { return .timeout }
        if e.contains("could not resolve") || e.contains("no route") || e.contains("connection refused") || e.contains("unreachable") {
            return .unreachable(firstLine(output.stderr))
        }
        return .remoteFailure("exit \(output.status): \(firstLine(output.stderr))")
    }

    /// First line of stderr, trimmed and length-limited, for display only.
    static func firstLine(_ s: String) -> String {
        let line = s.split(separator: "\n").first.map(String.init) ?? ""
        return String(line.trimmingCharacters(in: .whitespaces).prefix(160))
    }
}

/// Live provider: one read-only ssh query per poll. Requires Live mode via the gate.
public struct SSHServerProvider: ServerMetricsProvider {
    public let gate: LiveAccessGate
    public let runner: CommandRunner
    public let knownHostsPath: String
    public var isSimulated: Bool { false }

    public init(gate: LiveAccessGate, runner: CommandRunner = SystemCommandRunner(), knownHostsPath: String) {
        self.gate = gate
        self.runner = runner
        self.knownHostsPath = knownHostsPath
    }

    public func collect(_ server: ServerConfig) async throws -> ServerSnapshot {
        try gate.authorize(.remoteMonitoring)
        let args: [String]
        do {
            args = try SSHInvocation.monitoringArguments(server: server, knownHostsPath: knownHostsPath)
        } catch {
            throw ServerCollectionError.invalidConfiguration(error.localizedDescription)
        }
        let start = Date()
        let output: ProcessOutput
        do {
            output = try await runner.run(executable: SSHInvocation.executable, arguments: args, timeout: 25)
        } catch is TimeoutError {
            throw ServerCollectionError.timeout
        }
        guard output.status == 0 else { throw SSHInvocation.classify(output) }
        var snap = LinuxParsers.snapshot(from: output.stdout, timestamp: Date(), includeProcesses: server.allowProcessList)
        snap.collectionLatency = Date().timeIntervalSince(start)
        if !server.collectGPU { snap.gpuAvailability = .disabled }
        guard snap.cpuUsage != nil || snap.memoryTotal != nil else {
            throw ServerCollectionError.remoteFailure("Unrecognised output (is this a Linux host?)")
        }
        return snap
    }
}

/// Simulation provider: deterministic fictional fleet. Never touches the network.
public struct MockServerProvider: ServerMetricsProvider {
    public let clock: NexusClock
    public let latency: ClosedRange<Double>
    public var isSimulated: Bool { true }

    public init(clock: NexusClock = SystemClock(), latency: ClosedRange<Double> = 0.05...0.18) {
        self.clock = clock
        self.latency = latency
    }

    public func collect(_ server: ServerConfig) async throws -> ServerSnapshot {
        if latency.upperBound > 0 {
            guard await Task.pause(seconds: Double.random(in: latency)) else { throw CancellationError() }
        }
        let now = clock.now
        let profile = SimulatedFleet.profile(for: server)
        if profile.isOffline(at: now) { throw ServerCollectionError.timeout }
        var snap = profile.snapshot(at: now, includeProcesses: server.allowProcessList)
        if !server.collectGPU { snap.gpus = []; snap.gpuAvailability = .disabled; snap.gpuProcesses = nil }
        snap.collectionLatency = latency.lowerBound
        return snap
    }
}
