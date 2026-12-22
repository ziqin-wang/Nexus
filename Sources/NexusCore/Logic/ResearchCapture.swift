import Foundation

/// Turns one typed line into something to do or an experiment.
/// "重跑 baseline 明天 #Orion" → a to-do for Orion due tomorrow.
/// "稀疏注意力 lr=3e-4 layers=12" → an experiment with two parameters.
public struct ResearchCapture: Equatable, Sendable {
    public var title: String
    public var due: Date?
    /// The project named with "#", matched to an existing one when possible.
    public var project: String?
    public var params: [ResearchMetric]

    public init(_ raw: String, projects: [String] = [], now: Date, calendar: Calendar = .current) {
        var text = TextScan.tidy(raw)
        if let m = TextScan.first(#"(?:^|\s)[#＃](\S+)"#, in: text), let typed = m.groups[1] {
            let wanted = typed.lowercased()
            // "#orion" finds "Project Orion"; a name with spaces can be typed without them.
            project = projects.first { $0.lowercased() == wanted }
                ?? projects.first { $0.lowercased().replacingOccurrences(of: " ", with: "").contains(wanted) }
                ?? typed
            text = TextScan.removing(m.range, from: text)
        }
        var params: [ResearchMetric] = []
        while let m = TextScan.first(#"(?<![^\s,，;；])([\p{L}_][\w./\-]*)=([^\s,，;；]+)"#, in: text), let name = m.groups[1], let value = m.groups[2] {
            if !params.contains(where: { $0.name == name }) { params.append(ResearchMetric(name: name, value: value)) }
            text = TextScan.removing(m.range, from: text)
        }
        self.params = params
        if let found = NaturalDate.extract(text, now: now, calendar: calendar), !found.remainder.isEmpty {
            due = found.date
            text = found.remainder
        }
        title = text
    }
}

public enum ResearchText {
    /// Reads name/value pairs from whatever is pasted: "acc=0.91, loss: 0.3", one pair per line,
    /// "acc 0.91", or a flat JSON object. Later values replace earlier ones of the same name.
    public static func pairs(_ raw: String) -> [ResearchMetric] {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("{"), let data = text.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return object.sorted { $0.key < $1.key }.compactMap { key, value in
                switch value {
                case let n as NSNumber: ResearchMetric(name: clip(key, 40), value: n.stringValue)
                case let s as String where !s.isEmpty: ResearchMetric(name: clip(key, 40), value: clip(s, 80))
                default: nil
                }
            }
        }
        var out: [ResearchMetric] = []
        for piece in text.split(whereSeparator: { "\n,，;；".contains($0) }) {
            let part = piece.trimmingCharacters(in: .whitespaces)
            var name = "", value = ""
            if let i = part.firstIndex(where: { "=:：".contains($0) }) {
                name = part[..<i].trimmingCharacters(in: .whitespaces)
                value = part[part.index(after: i)...].trimmingCharacters(in: .whitespaces)
            } else if let i = part.lastIndex(where: \.isWhitespace) {
                name = part[..<i].trimmingCharacters(in: .whitespaces)
                value = String(part[part.index(after: i)...])
                guard ResearchMetric(name: name, value: value).number != nil else { continue }
            }
            guard !name.isEmpty, !value.isEmpty else { continue }
            let metric = ResearchMetric(name: clip(name, 40), value: clip(value, 80))
            if let i = out.firstIndex(where: { $0.name == metric.name }) { out[i] = metric } else { out.append(metric) }
        }
        return out
    }

    public static func text(_ pairs: [ResearchMetric]) -> String {
        pairs.map { "\($0.name) = \($0.value)" }.joined(separator: "\n")
    }

    private static func clip(_ s: String, _ n: Int) -> String { String(s.prefix(n)) }
}
