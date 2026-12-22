import Foundation

/// Display formatting in the active app language. All styles are value types, safe from any thread.
public enum NXFormat {
    static var locale: Locale { NXLocalization.shared.locale }

    public static func bytes(_ value: Double?, style: ByteCountFormatStyle.Style = .memory) -> String {
        guard let value, value.isFinite, value >= 0 else { return "—" }
        return Int64(value).formatted(ByteCountFormatStyle(style: style, allowedUnits: .all, spellsOutZero: false, includesActualByteCount: false, locale: locale))
    }

    public static func bytes(_ value: UInt64?, style: ByteCountFormatStyle.Style = .memory) -> String {
        guard let value else { return "—" }
        return bytes(Double(value), style: style)
    }

    /// Transfer speed with fixed units: B/s, KB/s, MB/s, GB/s (1 KB = 1000 B).
    public static func rate(_ bytesPerSecond: Double?) -> String {
        guard let v = bytesPerSecond, v.isFinite, v >= 0 else { return "—" }
        return decimalBytes(v) + "/s"
    }

    /// An amount of data transferred with fixed units: B, KB, MB, GB, TB (1 KB = 1000 B).
    public static func dataAmount(_ bytes: Double?) -> String {
        guard let v = bytes, v.isFinite, v >= 0 else { return "—" }
        return decimalBytes(v)
    }

    public static func dataAmount(_ bytes: UInt64?) -> String { dataAmount(bytes.map { Double($0) }) }

    private static func decimalBytes(_ v: Double) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = v, index = 0
        while value >= 999.5, index < units.count - 1 {
            value /= 1000
            index += 1
        }
        // Whole bytes; one decimal below 10 of a larger unit, otherwise whole numbers.
        let digits = index == 0 || value >= 9.95 ? 0 : 1
        return value.formatted(.number.precision(.fractionLength(digits)).grouping(.never).locale(locale)) + " " + units[index]
    }

    /// `fraction` in 0…1.
    public static func percent(_ fraction: Double?, digits: Int = 0) -> String {
        guard let f = fraction, f.isFinite else { return "—" }
        return f.formatted(.percent.precision(.fractionLength(digits)).locale(locale))
    }

    /// "+3.2%" / "−1.4%": a change relative to something.
    public static func signedPercent(_ fraction: Double, digits: Int = 1) -> String {
        fraction.formatted(.percent.precision(.fractionLength(0...digits)).sign(strategy: .always(includingZero: false)).locale(locale))
    }

    public static func number(_ value: Double?, digits: Int = 1) -> String {
        guard let v = value, v.isFinite else { return "—" }
        return v.formatted(.number.precision(.fractionLength(0...digits)).locale(locale))
    }

    public static func integer(_ value: Int?) -> String {
        guard let value else { return "—" }
        return value.formatted(.number.locale(locale))
    }

    public static func compact(_ value: Double?) -> String {
        guard let v = value, v.isFinite else { return "—" }
        return v.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)).locale(locale))
    }

    public static func milliseconds(_ ms: Double?) -> String {
        guard let ms, ms.isFinite else { return "—" }
        if ms < 1 { return "<1 ms" }
        if ms < 1000 { return "\(Int(ms.rounded())) ms" }
        return number(ms / 1000, digits: 1) + " s"
    }

    public static func duration(_ seconds: TimeInterval?, units: Int = 2) -> String {
        guard let s = seconds, s.isFinite, s >= 0 else { return "—" }
        if s < 60 { return L("%@s", Int(s)) }
        let total = Int(s)
        let d = total / 86_400, h = (total % 86_400) / 3_600, m = (total % 3_600) / 60
        var parts: [String] = []
        if d > 0 { parts.append(L("%@d", d)) }
        if h > 0 { parts.append(L("%@h", h)) }
        if m > 0 || parts.isEmpty { parts.append(L("%@m", m)) }
        return parts.prefix(units).joined(separator: " ")
    }

    public static func relative(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return L("never") }
        let delta = now.timeIntervalSince(date)
        if abs(delta) < 5 { return L("just now") }
        if delta > 0, delta < 60 { return L("%@s ago", Int(delta)) }
        let style = Date.RelativeFormatStyle(presentation: .named, unitsStyle: .abbreviated, locale: locale, calendar: NXLocalization.shared.calendar)
        return date.formatted(style)
    }

    public static func time(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale))
    }

    public static func dateTime(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale))
    }

    public static func day(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(locale: locale).month(.abbreviated).day())
    }

    /// A coming date the way one would say it: "Today", "Tomorrow", "Friday", "Jan 28", or how late it is.
    public static func due(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        switch days {
        case ..<(-1): return L("%@ days late", -days)
        case -1: return L("Yesterday")
        case 0: return L("Today")
        case 1: return L("Tomorrow")
        case 2...6: return date.formatted(Date.FormatStyle(locale: locale).weekday(.wide))
        default: return days < 300 ? day(date) : fullDay(date)
        }
    }

    public static func fullDay(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(locale: locale).year().month(.abbreviated).day())
    }

    public static func longDay(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(locale: locale).weekday(.wide).month(.wide).day())
    }

    public static func monthYear(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(locale: locale).year().month(.wide))
    }

    public static func currency(_ amount: Decimal?, code: String, digits: Int = 2) -> String {
        guard let amount else { return "—" }
        return amount.formatted(.currency(code: code).precision(.fractionLength(digits)).locale(locale))
    }

    public static func temperature(_ celsius: Double?) -> String {
        guard let c = celsius, c.isFinite else { return "—" }
        return number(c, digits: 1) + " °C"
    }

    public static func watts(_ w: Double?) -> String {
        guard let w, w.isFinite else { return "—" }
        return number(w, digits: 1) + " W"
    }
}

extension Decimal {
    public var doubleValue: Double { NSDecimalNumber(decimal: self).doubleValue }

    public func rounded(scale: Int = 2) -> Decimal {
        var input = self, output = Decimal()
        NSDecimalRound(&output, &input, scale, .bankers)
        return output
    }
}
