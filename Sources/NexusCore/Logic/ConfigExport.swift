import Foundation

/// Portable configuration bundle. Secrets are never included; connection details
/// (hosts, usernames, key paths, URLs) are redacted unless the user opts in.
public struct ConfigBundle: Codable, Sendable, Equatable {
    public static let redacted = "<redacted>"

    public var format: String
    public var exportedAt: Date
    public var includesConnectionDetails: Bool
    public var servers: [ServerConfig]
    public var sshHosts: [SSHHost]
    public var topology: TopologyDocument
    public var probes: [ProbeConfig]
    public var subscriptions: [Subscription]
    public var research: [ResearchTask]
    public var aiRecords: [AIUsageRecord]
    public var aiQuotas: [AIQuota]

    public init(exportedAt: Date, includesConnectionDetails: Bool, servers: [ServerConfig], sshHosts: [SSHHost], topology: TopologyDocument, probes: [ProbeConfig], subscriptions: [Subscription], research: [ResearchTask], aiRecords: [AIUsageRecord], aiQuotas: [AIQuota]) {
        self.format = "nexus.config.v1"
        self.exportedAt = exportedAt
        self.includesConnectionDetails = includesConnectionDetails
        self.servers = servers
        self.sshHosts = sshHosts
        self.topology = topology
        self.probes = probes
        self.subscriptions = subscriptions
        self.research = research
        self.aiRecords = aiRecords
        self.aiQuotas = aiQuotas
    }

    /// Returns a copy with connection details replaced by placeholders.
    public func redactingConnectionDetails() -> ConfigBundle {
        var b = self
        b.includesConnectionDetails = false
        b.servers = servers.map { s in
            var s = s
            s.name = Self.redacted
            s.sshAlias = nil
            s.tags = []
            s.notes = ""
            s.port = 22
            s.host = Self.redacted
            s.username = Self.redacted
            if case .identityFile = s.auth { s.auth = .identityFile(path: Self.redacted) }
            s.monitoringEnabled = false
            return s
        }
        b.sshHosts = sshHosts.map { h in
            var h = h
            h.name = Self.redacted
            h.alias = nil
            h.group = ""
            h.notes = ""
            h.tags = []
            h.port = 22
            h.host = Self.redacted
            h.username = Self.redacted
            h.identityFile = h.identityFile == nil ? nil : Self.redacted
            return h
        }
        b.topology = TopologyDocument(name:Self.redacted)
        b.probes = probes.map { p in
            var p = p
            p.name = Self.redacted
            p.scope = .standalone
            p.expectations = []
            p.target = ProbeTarget(host: Self.redacted, port: nil, url: p.target.url == nil ? nil : Self.redacted)
            p.baseline = p.baseline == nil ? nil : Self.redacted
            p.enabled = false
            return p
        }
        b.research = research.map { t in
            var t = t
            t.logSource = .none
            t.notes = ""
            t.resultSummary = ""
            t.tags = []
            t.metrics = []
            t.name = Self.redacted
            t.project = Self.redacted
            return t
        }
        b.subscriptions = subscriptions.map { var s = $0; s.paymentNote = ""; s.notes = ""; return s }
        b.aiRecords = aiRecords.map { var r = $0; r.note = ""; return r }
        return b
    }

    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    /// Imported configurations always arrive with live monitoring and checks switched off.
    public func sanitizedForImport() -> ConfigBundle {
        var b = self
        b.servers = servers.map { var s = $0; s.monitoringEnabled = false; return s }
        b.probes = probes.map { var p = $0; p.enabled = false; return p }
        return b
    }
}
