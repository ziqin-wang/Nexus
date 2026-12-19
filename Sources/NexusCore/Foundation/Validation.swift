import Foundation
import Darwin

public enum ValidationError: Error, Equatable, LocalizedError, Sendable {
    case empty(String)
    case tooLong(String, Int)
    case controlCharacters(String)
    case forbiddenCharacters(String)
    case invalidHost
    case invalidPort
    case invalidUsername
    case invalidPath
    case invalidURL
    case unsupportedScheme
    case outOfRange(String)

    public var errorDescription: String? {
        switch self {
        case .empty(let f): L("%@ is required.", L(f))
        case .tooLong(let f, let max): L("%@ must be at most %@ characters.", L(f), max)
        case .controlCharacters(let f): L("%@ contains control characters.", L(f))
        case .forbiddenCharacters(let f): L("%@ contains characters that are not allowed.", L(f))
        case .invalidHost: L("Enter a valid hostname, IPv4 or IPv6 address.")
        case .invalidPort: L("Port must be between 1 and 65535.")
        case .invalidUsername: L("Usernames may contain letters, digits, '.', '_' and '-', and must not start with '-'.")
        case .invalidPath: L("Enter an absolute file path without line breaks or control characters.")
        case .invalidURL: L("Enter a complete http:// or https:// URL.")
        case .unsupportedScheme: L("Only http and https URLs are supported.")
        case .outOfRange(let f): L("%@ is out of range.", L(f))
        }
    }
}

/// Strict validators for anything that reaches a process argument, file or URL.
/// The rules are allow-lists: inputs are rejected rather than escaped.
public enum InputValidator {
    private static let shellMeta = CharacterSet(charactersIn: ";|&$`\\'\"<>(){}[]*?!#~^%=, \t\r\n")

    public static func hasControlCharacters(_ s: String) -> Bool {
        s.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    public static func displayName(_ raw: String, field: String = "Name", maxLength: Int = 80) throws -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { throw ValidationError.empty(field) }
        guard s.count <= maxLength else { throw ValidationError.tooLong(field, maxLength) }
        guard !hasControlCharacters(s) else { throw ValidationError.controlCharacters(field) }
        return s
    }

    public static func optionalText(_ raw: String, field: String, maxLength: Int = 2_000) throws -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.count <= maxLength else { throw ValidationError.tooLong(field, maxLength) }
        let disallowed = s.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) && $0 != "\n" && $0 != "\t" }
        guard !disallowed else { throw ValidationError.controlCharacters(field) }
        return s
    }

    public static func isIPv4(_ s: String) -> Bool {
        var addr = in_addr()
        return s.withCString { inet_pton(AF_INET, $0, &addr) } == 1
    }

    public static func isIPv6(_ s: String) -> Bool {
        var addr = in6_addr()
        return s.withCString { inet_pton(AF_INET6, $0, &addr) } == 1
    }

    /// RFC 1123 hostname, IPv4 dotted quad, or IPv6 literal (optionally bracketed).
    public static func host(_ raw: String) throws -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { throw ValidationError.empty("Host") }
        guard s.count <= 253 else { throw ValidationError.tooLong("Host", 253) }
        guard !hasControlCharacters(s) else { throw ValidationError.controlCharacters("Host") }
        guard !s.hasPrefix("-") else { throw ValidationError.invalidHost }

        var literal = s
        if literal.hasPrefix("["), literal.hasSuffix("]") {
            literal = String(literal.dropFirst().dropLast())
            guard isIPv6(literal) else { throw ValidationError.invalidHost }
            return literal
        }
        if isIPv4(literal) || isIPv6(literal) { return literal }

        // Looks numeric but is not a valid IPv4 address (e.g. 999.1.1.1) -> reject.
        if literal.allSatisfy({ $0.isNumber || $0 == "." }) { throw ValidationError.invalidHost }

        let labels = literal.split(separator: ".", omittingEmptySubsequences: false)
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-")
        for label in labels {
            guard !label.isEmpty, label.count <= 63 else { throw ValidationError.invalidHost }
            guard label.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { throw ValidationError.invalidHost }
            guard !label.hasPrefix("-"), !label.hasSuffix("-") else { throw ValidationError.invalidHost }
        }
        return literal
    }

    public static func port(_ value: Int) throws -> Int {
        guard (1...65_535).contains(value) else { throw ValidationError.invalidPort }
        return value
    }

    public static func port(_ raw: String) throws -> Int {
        guard let v = Int(raw.trimmingCharacters(in: .whitespaces)) else { throw ValidationError.invalidPort }
        return try port(v)
    }

    public static func username(_ raw: String) throws -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { throw ValidationError.empty("Username") }
        guard s.count <= 64 else { throw ValidationError.tooLong("Username", 64) }
        guard let first = s.unicodeScalars.first,
              CharacterSet.letters.contains(first) || first == "_" else { throw ValidationError.invalidUsername }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        guard s.unicodeScalars.allSatisfy({ allowed.contains($0) && $0.isASCII }) else { throw ValidationError.invalidUsername }
        return s
    }

    /// Absolute path to a file the user chose. NEXUS stores the path only; it never reads key material.
    public static func filePath(_ raw: String) throws -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { throw ValidationError.empty("Path") }
        guard s.count <= 1_024 else { throw ValidationError.tooLong("Path", 1_024) }
        guard s.hasPrefix("/"), !hasControlCharacters(s) else { throw ValidationError.invalidPath }
        guard !s.split(separator: "/").contains("..") else { throw ValidationError.invalidPath }
        return s
    }

    public static func httpURL(_ raw: String) throws -> URL {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { throw ValidationError.empty("URL") }
        guard s.count <= 2_048, !hasControlCharacters(s), !s.contains(" ") else { throw ValidationError.invalidURL }
        guard let comps = URLComponents(string: s), let scheme = comps.scheme?.lowercased() else { throw ValidationError.invalidURL }
        guard scheme == "http" || scheme == "https" else { throw ValidationError.unsupportedScheme }
        guard let host = comps.host, !host.isEmpty else { throw ValidationError.invalidURL }
        _ = try self.host(host)
        guard comps.user == nil, comps.password == nil else { throw ValidationError.forbiddenCharacters("URL") }
        if let p = comps.port { _ = try port(p) }
        guard let url = comps.url else { throw ValidationError.invalidURL }
        return url
    }

    public static func tag(_ raw: String) throws -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { throw ValidationError.empty("Tag") }
        guard s.count <= 32 else { throw ValidationError.tooLong("Tag", 32) }
        guard !hasControlCharacters(s), !s.contains(",") else { throw ValidationError.forbiddenCharacters("Tag") }
        return s
    }

    public static func tags(fromCommaSeparated raw: String) throws -> [String] {
        var seen = Set<String>()
        return try raw.split(separator: ",").compactMap { part in
            let t = try tag(String(part))
            return seen.insert(t.lowercased()).inserted ? t : nil
        }
    }

    /// An ssh_config `Host` alias: letters, digits, '.', '_' and '-', not starting with '-'.
    public static func sshAlias(_ raw: String) throws -> String {
        let s = raw.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { throw ValidationError.empty("SSH config name") }
        guard s.count <= 64 else { throw ValidationError.tooLong("SSH config name", 64) }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        guard !s.hasPrefix("-"), s.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { throw ValidationError.forbiddenCharacters("SSH config name") }
        return s
    }

    /// Lower-case alias derived from a display name ("Server Alpha" → "server-alpha").
    public static func suggestedAlias(from name: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789._-")
        var out = ""
        for scalar in name.lowercased().unicodeScalars {
            if allowed.contains(scalar) { out.unicodeScalars.append(scalar) } else if !out.hasSuffix("-") { out.append("-") }
        }
        let trimmed = out.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return trimmed.isEmpty ? "host" : String(trimmed.prefix(64))
    }

    public static func containsShellMetacharacters(_ s: String) -> Bool {
        s.unicodeScalars.contains { shellMeta.contains($0) }
    }

    public static func currencyCode(_ raw: String) throws -> String {
        let s = raw.trimmingCharacters(in: .whitespaces).uppercased()
        guard s.count == 3, s.allSatisfy({ $0.isASCII && $0.isLetter }) else { throw ValidationError.forbiddenCharacters("Currency") }
        return s
    }
}

/// POSIX shell quoting for the rare case a command must be shown or written as text.
public enum ShellQuote {
    public static func single(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Leaves simple tokens bare for readability; quotes everything else.
    public static func display(_ s: String) -> String {
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-/:@+=")
        if !s.isEmpty, s.unicodeScalars.allSatisfy({ safe.contains($0) }) { return s }
        return single(s)
    }

    public static func join(_ args: [String]) -> String {
        args.map(display).joined(separator: " ")
    }
}
