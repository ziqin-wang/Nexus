import Foundation

/// One concrete `Host` alias from an ssh_config file, with the few options NEXUS uses.
/// Proxy and forwarding settings are never stored; only a flag records that the host needs a jump.
public struct SSHConfigEntry: Sendable, Equatable, Identifiable {
    public var alias: String
    public var hostName: String?
    public var user: String?
    public var port: Int?
    public var identityFile: String?
    /// ProxyJump/ProxyCommand present. Terminal connections through the alias still work;
    /// background monitoring (which runs ssh with `-F none`) cannot use it.
    public var usesJumpHost: Bool

    public var id: String { alias }

    public init(alias: String, hostName: String? = nil, user: String? = nil, port: Int? = nil, identityFile: String? = nil, usesJumpHost: Bool = false) {
        self.alias = alias
        self.hostName = hostName
        self.user = user
        self.port = port
        self.identityFile = identityFile
        self.usesJumpHost = usesJumpHost
    }
}

public struct SSHConfigParseResult: Sendable, Equatable {
    public var entries: [SSHConfigEntry]
    /// `Include` lines are reported but not followed: NEXUS only reads the file you chose.
    public var skippedIncludes: Int
}

/// Read-only parser for the subset of ssh_config(5) NEXUS needs. Runs only when the user picks
/// a file in "Import from SSH Config…"; never reads any file by itself.
public enum SSHConfigParser {
    public static let maxBytes = 1_048_576
    public static let maxEntries = 500

    private struct Block {
        var patterns: [String]
        var options: [(String, String)] = []
    }

    public static func parse(_ text: String, home: String = NSHomeDirectory()) -> SSHConfigParseResult {
        var global = Block(patterns: ["*"])
        var blocks: [Block] = []
        var current: Int? = nil       // index into blocks; nil = global section
        var inMatch = false
        var includes = 0

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let (key, value) = split(line) else { continue }
            switch key {
            case "host":
                blocks.append(Block(patterns: tokens(value)))
                current = blocks.count - 1
                inMatch = false
            case "match":
                inMatch = true   // Match criteria are not evaluated; their options are ignored.
            case "include":
                includes += 1
            default:
                guard !inMatch else { continue }
                if let i = current { blocks[i].options.append((key, value)) } else { global.options.append((key, value)) }
            }
        }

        var aliases: [String] = []
        for b in blocks {
            for p in b.patterns where !p.hasPrefix("!") && !p.contains("*") && !p.contains("?") && !aliases.contains(p) {
                aliases.append(p)
            }
        }

        let entries = aliases.prefix(maxEntries).map { alias -> SSHConfigEntry in
            var values: [String: String] = [:]
            var jump = false
            for b in [global] + blocks where matches(alias, b.patterns) {
                for (k, v) in b.options {
                    if (k == "proxyjump" || k == "proxycommand"), v.lowercased() != "none" { jump = true }
                    if values[k] == nil { values[k] = v }   // first obtained value wins, as in ssh
                }
            }
            let hostName = values["hostname"].map { unquote($0).replacingOccurrences(of: "%h", with: alias) }
            let identity = values["identityfile"].map { expand(unquote(tokens($0).first ?? $0), home: home, alias: alias) }
            return SSHConfigEntry(alias: alias, hostName: hostName, user: values["user"].map(unquote),
                                  port: values["port"].flatMap { Int(unquote($0)) }, identityFile: identity, usesJumpHost: jump)
        }
        return SSHConfigParseResult(entries: Array(entries), skippedIncludes: includes)
    }

    /// `Keyword value`, `Keyword=value` or `Keyword = value`; keywords are case-insensitive.
    static func split(_ line: String) -> (String, String)? {
        guard let idx = line.firstIndex(where: { $0 == " " || $0 == "\t" || $0 == "=" }) else { return nil }
        let key = line[..<idx].lowercased()
        var rest = line[idx...].drop(while: { $0 == " " || $0 == "\t" })
        if rest.first == "=" { rest = rest.dropFirst().drop(while: { $0 == " " || $0 == "\t" }) }
        let value = rest.trimmingCharacters(in: .whitespaces)
        return key.isEmpty || value.isEmpty ? nil : (key, value)
    }

    /// Whitespace-separated tokens, honouring double quotes.
    static func tokens(_ s: String) -> [String] {
        var out: [String] = [], cur = "", quoted = false
        for c in s {
            if c == "\"" { quoted.toggle(); continue }
            if (c == " " || c == "\t") && !quoted {
                if !cur.isEmpty { out.append(cur); cur = "" }
            } else {
                cur.append(c)
            }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    static func unquote(_ s: String) -> String {
        s.count >= 2 && s.hasPrefix("\"") && s.hasSuffix("\"") ? String(s.dropFirst().dropLast()) : s
    }

    static func expand(_ path: String, home: String, alias: String) -> String {
        var p = path
        if p == "~" { p = home } else if p.hasPrefix("~/") { p = home + p.dropFirst() }
        return p.replacingOccurrences(of: "%d", with: home).replacingOccurrences(of: "%h", with: alias)
    }

    static func matches(_ alias: String, _ patterns: [String]) -> Bool {
        var positive = false
        for p in patterns {
            if p.hasPrefix("!") {
                if glob(String(p.dropFirst()), alias) { return false }
            } else if glob(p, alias) {
                positive = true
            }
        }
        return positive
    }

    /// ssh_config glob: `*` any run, `?` one character, case-sensitive.
    static func glob(_ pattern: String, _ text: String) -> Bool {
        let p = Array(pattern), t = Array(text)
        var pi = 0, ti = 0, star = -1, mark = 0
        while ti < t.count {
            if pi < p.count && (p[pi] == "?" || p[pi] == t[ti]) { pi += 1; ti += 1 }
            else if pi < p.count && p[pi] == "*" { star = pi; mark = ti; pi += 1 }
            else if star >= 0 { pi = star + 1; mark += 1; ti = mark }
            else { return false }
        }
        while pi < p.count && p[pi] == "*" { pi += 1 }
        return pi == p.count
    }
}
