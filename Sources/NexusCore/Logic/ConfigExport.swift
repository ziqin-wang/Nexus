import Foundation

/// Portable configuration bundle. Secrets are never included; connection details
/// (hosts, usernames, key paths, URLs) are redacted unless the user opts in. Older bundles may
/// still carry `topology` and `probes` from the retired network checks; those keys are ignored.
public struct ConfigBundle: Codable, Sendable, Equatable {
    public static let redacted = "<redacted>"

    public var format: String
    public var exportedAt: Date
    public var includesConnectionDetails: Bool
    public var servers: [ServerConfig]
    public var sshHosts: [SSHHost]
    public var subscriptions: [Subscription]
    public var research: [ResearchTask]
    /// Absent in bundles written before 1.5; projects are then rebuilt from the experiments.
    public var researchProjects: [ResearchProject]?
    public var aiRecords: [AIUsageRecord]
    public var aiQuotas: [AIQuota]

    public init(exportedAt: Date, includesConnectionDetails: Bool, servers: [ServerConfig], sshHosts: [SSHHost], subscriptions: [Subscription], research: [ResearchTask], researchProjects: [ResearchProject]? = nil, aiRecords: [AIUsageRecord], aiQuotas: [AIQuota]) {
        self.format = "nexus.config.v1"
        self.exportedAt = exportedAt
        self.includesConnectionDetails = includesConnectionDetails
        self.servers = servers
        self.sshHosts = sshHosts
        self.subscriptions = subscriptions
        self.research = research
        self.researchProjects = researchProjects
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
        b.research = research.map { t in
            var t = t
            t.logSource = .none
            t.notes = ""
            t.resultSummary = ""
            t.tags = []
            t.metrics = []
            t.params = nil
            t.purpose = nil
            t.name = Self.redacted
            t.project = Self.redacted
            return t
        }
        // Projects are free text from end to end: nothing useful is left once it is removed.
        b.researchProjects = nil
        b.subscriptions = subscriptions.map { var s = $0; s.paymentNote = ""; s.notes = ""; s.account = nil; s.url = nil; return s }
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
        return b
    }
}
