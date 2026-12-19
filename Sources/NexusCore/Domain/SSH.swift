import Foundation

public struct SSHHost: Codable, Identifiable, Sendable, Hashable {
    public var id: UUID
    public var name: String
    public var host: String
    public var port: Int
    public var username: String
    /// Optional key path passed to ssh with `-i`. NEXUS never reads the file.
    public var identityFile: String?
    public var group: String
    public var tags: [String]
    public var isFavorite: Bool
    public var notes: String
    public var lastConnectedAt: Date?
    public var connectCount: Int
    public var createdAt: Date
    /// The `Host` name this machine has (or would have) in an ssh_config file.
    public var alias: String?
    /// Imported from the user's ssh_config: Terminal connects with `ssh <alias>`, so the user's own
    /// configuration (jump hosts, keys) applies. NEXUS itself never reads that file afterwards.
    public var connectViaAlias: Bool?

    /// Effective ssh_config name: the stored alias, or one derived from the display name.
    public var configName: String { alias.flatMap { $0.isEmpty ? nil : $0 } ?? InputValidator.suggestedAlias(from: name) }

    public init(id: UUID = UUID(), name: String, host: String, port: Int = 22, username: String, identityFile: String? = nil, group: String = "General", tags: [String] = [], isFavorite: Bool = false, notes: String = "", lastConnectedAt: Date? = nil, connectCount: Int = 0, createdAt: Date = Date(), alias: String? = nil, connectViaAlias: Bool? = nil) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.username = username
        self.identityFile = identityFile
        self.group = group
        self.tags = tags
        self.isFavorite = isFavorite
        self.notes = notes
        self.lastConnectedAt = lastConnectedAt
        self.connectCount = connectCount
        self.createdAt = createdAt
        self.alias = alias
        self.connectViaAlias = connectViaAlias
    }

    public func validated() throws -> SSHHost {
        var copy = self
        copy.name = try InputValidator.displayName(name, field: "Name")
        copy.host = try InputValidator.host(host)
        copy.port = try InputValidator.port(port)
        copy.username = try InputValidator.username(username)
        if let path = identityFile, !path.trimmingCharacters(in: .whitespaces).isEmpty {
            copy.identityFile = try InputValidator.filePath(path)
        } else {
            copy.identityFile = nil
        }
        let g = group.trimmingCharacters(in: .whitespaces)
        copy.group = g.isEmpty ? "General" : try InputValidator.displayName(g, field: "Group", maxLength: 40)
        copy.tags = try tags.map(InputValidator.tag)
        copy.notes = try InputValidator.optionalText(notes, field: "Notes")
        if let a = alias, !a.trimmingCharacters(in: .whitespaces).isEmpty {
            copy.alias = try InputValidator.sshAlias(a)
        } else {
            copy.alias = nil
            copy.connectViaAlias = nil
        }
        return copy
    }
}

public enum TerminalLaunchRequest: Sendable, Equatable {
    /// `ssh://user@host:port` handled by the system's default terminal.
    case url(URL)
    /// A one-off `.command` script opened in Terminal (needed for options such as `-i`).
    case script(contents: String)
}

/// Builds ssh invocations from validated fields only. Nothing is ever interpolated into a shell
/// unquoted: process launches use argument vectors, and text forms are single-quoted.
public enum SSHCommandBuilder {
    public static func arguments(for host: SSHHost) throws -> [String] {
        let h = try host.validated()
        if h.connectViaAlias == true, let alias = h.alias {
            return ["--", alias]   // resolved by the user's own ssh_config in Terminal
        }
        var args = ["-p", String(h.port), "-l", h.username]
        if let key = h.identityFile { args += ["-i", key, "-o", "IdentitiesOnly=yes"] }
        args += ["--", h.host]
        return args
    }

    public static func displayCommand(for host: SSHHost) throws -> String {
        "ssh " + ShellQuote.join(try arguments(for: host))
    }

    /// The host written the way it would appear in an ssh_config file (display only; never written to disk).
    public static func configSnippet(for host: SSHHost) -> String {
        var lines = ["Host \(host.configName)"]
        lines.append("    HostName \(host.host)")
        lines.append("    User \(host.username)")
        lines.append("    Port \(host.port)")
        if let key = host.identityFile, !key.isEmpty {
            lines.append("    IdentityFile \(key.contains(" ") ? "\"\(key)\"" : key)")
            lines.append("    IdentitiesOnly yes")
        }
        return lines.joined(separator: "\n")
    }

    public static func launchRequest(for host: SSHHost) throws -> TerminalLaunchRequest {
        let h = try host.validated()
        if h.connectViaAlias == true, let alias = h.alias {
            var comps = URLComponents()
            comps.scheme = "ssh"
            comps.host = alias
            if let url = comps.url { return .url(url) }
        }
        if h.identityFile == nil {
            var comps = URLComponents()
            comps.scheme = "ssh"
            comps.user = h.username
            comps.host = InputValidator.isIPv6(h.host) ? "[\(h.host)]" : h.host
            comps.port = h.port
            if let url = comps.url { return .url(url) }
        }
        let args = try arguments(for: h).map(ShellQuote.single).joined(separator: " ")
        let script = """
        #!/bin/sh
        # Generated by NEXUS for a single user-initiated connection. Safe to delete.
        rm -f -- "$0"
        exec /usr/bin/ssh \(args)
        """
        return .script(contents: script)
    }
}
