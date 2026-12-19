import Foundation

/// Minimal dotted-path extraction: `data.items[0].name`, optional leading `$.`.
public enum JSONPath {
    public enum Component: Equatable { case key(String), index(Int) }

    public static func parse(_ path: String) -> [Component]? {
        var p = path.trimmingCharacters(in: .whitespaces)
        if p.hasPrefix("$") { p.removeFirst(); if p.hasPrefix(".") { p.removeFirst() } }
        guard !p.isEmpty else { return [] }
        var components: [Component] = []
        for segment in p.split(separator: ".", omittingEmptySubsequences: false) {
            guard !segment.isEmpty else { return nil }
            var rest = Substring(segment)
            if let bracket = rest.firstIndex(of: "[") {
                let key = rest[..<bracket]
                if !key.isEmpty { components.append(.key(String(key))) }
                rest = rest[bracket...]
                while rest.hasPrefix("[") {
                    guard let close = rest.firstIndex(of: "]"), let idx = Int(rest[rest.index(after: rest.startIndex)..<close]), idx >= 0 else { return nil }
                    components.append(.index(idx))
                    rest = rest[rest.index(after: close)...]
                }
                guard rest.isEmpty else { return nil }
            } else {
                components.append(.key(String(rest)))
            }
        }
        return components
    }

    public static func value(in json: Any, path: String) -> Any? {
        guard let components = parse(path) else { return nil }
        var current: Any? = json
        for c in components {
            switch c {
            case .key(let k): current = (current as? [String: Any])?[k]
            case .index(let i):
                guard let arr = current as? [Any], arr.indices.contains(i) else { return nil }
                current = arr[i]
            }
        }
        return current
    }

    /// Canonical string form used for comparisons and baselines.
    public static func stringify(_ value: Any?) -> String? {
        switch value {
        case nil, is NSNull: return nil
        case let s as String: return s
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
            return n.stringValue
        case let v?:
            guard JSONSerialization.isValidJSONObject(v),
                  let data = try? JSONSerialization.data(withJSONObject: v, options: [.sortedKeys]) else { return "\(v)" }
            return String(decoding: data, as: UTF8.self)
        }
    }
}
