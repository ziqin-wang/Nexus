import Foundation

/// Minimal regular-expression helper for the quick-entry parsers.
enum TextScan {
    struct Match {
        var range: Range<String.Index>
        var groups: [String?]
        func int(_ i: Int) -> Int? { groups.indices.contains(i) ? groups[i].flatMap { Int($0) } : nil }
    }

    static func all(_ pattern: String, in text: String) -> [Match] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { m in
            guard let range = Range(m.range, in: text) else { return nil }
            let groups = (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: text).map { String(text[$0]) } }
            return Match(range: range, groups: groups)
        }
    }

    static func first(_ pattern: String, in text: String) -> Match? { all(pattern, in: text).first }

    /// `text` without `range`, whitespace collapsed.
    static func removing(_ range: Range<String.Index>, from text: String) -> String {
        tidy(String(text[..<range.lowerBound]) + " " + String(text[range.upperBound...]))
    }

    static func tidy(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ,，;；、·"))
    }

    /// "3", "三", "十", "两" → a small number.
    static func number(_ raw: String?) -> Int? {
        guard let raw else { return nil }
        if let n = Int(raw) { return n }
        return ["一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9, "十": 10][raw]
    }
}

/// Finds a day written the way people write it, in Chinese or English: "明天", "周五", "下周三",
/// "12月30日", "1/28", "3 天后", "tomorrow", "next Friday", "Jan 28", "2027-01-28".
public enum NaturalDate {
    public struct Found: Equatable, Sendable {
        public var date: Date
        /// The text without the date.
        public var remainder: String
    }

    /// - Parameter anywhere: when false, only a date at the start or end of the text counts, so a
    ///   title such as "用 3/4 的数据重训" keeps its fraction.
    public static func extract(_ text: String, now: Date, calendar: Calendar = .current, anywhere: Bool = false) -> Found? {
        let source = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let today = calendar.startOfDay(for: now)
        for rule in rules {
            for m in TextScan.all(rule.pattern, in: source) {
                let range = widened(m.range, in: source)
                guard anywhere || range.lowerBound == source.startIndex || range.upperBound == source.endIndex,
                      let date = rule.resolve(m, today, calendar) else { continue }
                return Found(date: calendar.startOfDay(for: date), remainder: TextScan.removing(range, from: source))
            }
        }
        return nil
    }

    /// Takes the words that only belong to the date along: "周五前", "before Friday". Words that merely
    /// start with 前 ("周五前往", "明天前端评审") stay in the title.
    private static func widened(_ range: Range<String.Index>, in text: String) -> Range<String.Index> {
        let after = text[range.upperBound...].range(of: #"^\s*(之前|以前|前(?![往端期沿置景后面天年半缀言台人]))"#, options: .regularExpression)
        let before = text[..<range.lowerBound].range(of: #"(^|\s)(before|by|on|due|until)\s+$"#, options: [.regularExpression, .caseInsensitive])
        return (before?.lowerBound ?? range.lowerBound)..<(after?.upperBound ?? range.upperBound)
    }

    private struct Rule: Sendable {
        var pattern: String
        var resolve: @Sendable (TextScan.Match, Date, Calendar) -> Date?
    }

    private static let months = "jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec"
    private static let weekdays = "monday|tuesday|wednesday|thursday|friday|saturday|sunday|mon|tues|tue|wed|thurs|thu|fri|sat|sun"

    private static let rules: [Rule] = [
        Rule(pattern: #"(?<!\d)(\d{4})[-/.年](\d{1,2})[-/.月](\d{1,2})[日号]?(?!\d)"#) { m, _, cal in
            day(m.int(1), m.int(2), m.int(3), cal)
        },
        Rule(pattern: #"(?<!\d)(\d{1,2})\s*月\s*(\d{1,2})\s*[日号]?"#) { m, today, cal in upcoming(m.int(1), m.int(2), today, cal) },
        Rule(pattern: #"(?<![\d./=\-])(\d{1,2})/(\d{1,2})(?![\d/.])"#) { m, today, cal in upcoming(m.int(1), m.int(2), today, cal) },
        Rule(pattern: "\\b(\(months))[a-z]*\\.?\\s+(\\d{1,2})(?:st|nd|rd|th)?\\b") { m, today, cal in upcoming(month(m.groups[1]), m.int(2), today, cal) },
        Rule(pattern: "\\b(\\d{1,2})(?:st|nd|rd|th)?\\s+(\(months))[a-z]*\\b") { m, today, cal in upcoming(month(m.groups[2]), m.int(1), today, cal) },
        Rule(pattern: #"大后天|后天|明天|明日|今天|今日|今晚|\btomorrow\b|\btoday\b|\btonight\b"#) { m, today, cal in
            let offsets = ["大后天": 3, "后天": 2, "明天": 1, "明日": 1, "tomorrow": 1]
            return cal.date(byAdding: .day, value: offsets[(m.groups[0] ?? "").lowercased()] ?? 0, to: today)
        },
        Rule(pattern: #"(\d{1,3}|[一二两三四五六七八九十])\s*(天|周|星期|个?月|年)(?:以?后|之后)"#) { m, today, cal in
            add(TextScan.number(m.groups[1]), m.groups[2], today, cal)
        },
        Rule(pattern: #"\bin\s+(\d{1,3})\s+(day|week|month|year)s?\b"#) { m, today, cal in add(m.int(1), m.groups[2], today, cal) },
        Rule(pattern: #"(下|这|本)?个?(?:周|星期|礼拜)([一二三四五六日天])"#) { m, today, cal in
            guard let index = "一二三四五六日天".firstIndex(of: Character(m.groups[2] ?? "")) else { return nil }
            return weekday(min(6, "一二三四五六日天".distance(from: "一二三四五六日天".startIndex, to: index)), next: m.groups[1] == "下", today, cal)
        },
        Rule(pattern: "\\b(?:(next|this)\\s+)?(\(weekdays))\\b") { m, today, cal in
            let names = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]
            guard let name = m.groups[2]?.lowercased().prefix(3), let index = names.firstIndex(of: String(name)) else { return nil }
            return weekday(index, next: m.groups[1]?.lowercased() == "next", today, cal)
        },
        Rule(pattern: #"月底|月末|\bend of (?:the )?month\b"#) { _, today, cal in
            cal.dateInterval(of: .month, for: today).flatMap { cal.date(byAdding: .day, value: -1, to: $0.end) }
        },
        Rule(pattern: #"(?<![\d.])(\d{1,2})\s*[号日](?!\d)|\b(?:the\s+)?(\d{1,2})(?:st|nd|rd|th)\b"#) { m, today, cal in
            guard let d = m.int(1) ?? m.int(2), (1...31).contains(d) else { return nil }
            return cal.nextDate(after: today.addingTimeInterval(-1), matching: DateComponents(day: d), matchingPolicy: .previousTimePreservingSmallerComponents)
        },
    ]

    private static func month(_ s: String?) -> Int? {
        guard let s else { return nil }
        return months.split(separator: "|").firstIndex { $0 == s.lowercased().prefix(3) }.map { $0 + 1 }
    }

    private static func day(_ y: Int?, _ m: Int?, _ d: Int?, _ cal: Calendar) -> Date? {
        guard let y, let m, let d, (1...12).contains(m), (1...31).contains(d) else { return nil }
        let c = DateComponents(year: y, month: m, day: d)
        guard let date = cal.date(from: c), cal.component(.day, from: date) == d else { return nil }
        return date
    }

    /// The next time this month and day come around, today included.
    private static func upcoming(_ m: Int?, _ d: Int?, _ today: Date, _ cal: Calendar) -> Date? {
        let year = cal.component(.year, from: today)
        guard let date = day(year, m, d, cal) ?? day(year + 1, m, d, cal) else { return nil }
        return date >= today ? date : day(year + 1, m, d, cal)
    }

    private static func add(_ n: Int?, _ unit: String?, _ today: Date, _ cal: Calendar) -> Date? {
        guard let n, let unit = unit?.lowercased() else { return nil }
        switch unit {
        case "天", "day": return cal.date(byAdding: .day, value: n, to: today)
        case "周", "星期", "week": return cal.date(byAdding: .day, value: 7 * n, to: today)
        case "年", "year": return cal.date(byAdding: .year, value: n, to: today)
        default: return cal.date(byAdding: .month, value: n, to: today)
        }
    }

    /// `index` counts from Monday. Without "next" it is the coming one, today included; with "next"
    /// it is that day of the following Monday-to-Sunday week.
    private static func weekday(_ index: Int, next: Bool, _ today: Date, _ cal: Calendar) -> Date? {
        let current = (cal.component(.weekday, from: today) + 5) % 7
        let offset = next ? 7 - current + index : (index - current + 7) % 7
        return cal.date(byAdding: .day, value: offset, to: today)
    }
}
