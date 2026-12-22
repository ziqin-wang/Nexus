import Foundation

/// Files for other programs: a table for spreadsheets and a calendar with reminders.
public enum SubscriptionExport {
    // MARK: CSV

    public static func csv(_ subs: [Subscription], now: Date, calendar: Calendar = .current) -> String {
        let header = ["Service", "Plan", "Status", "Price", "Currency", "Billing", "My monthly cost", "Next date", "Started", "Category", "Payment method", "Account", "Website", "Notes"].map { L($0) }
        let rows = subs.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }.map { s -> [String] in
            // Adding up the monthly column gives the figure the app shows; what is not running has no next date.
            let status = s.status(now: now, calendar: calendar)
            return [s.name, s.plan, status.title, "\(s.price)", s.currency, s.cycle.title, "\(status == .active ? SubscriptionMath.monthlyCost(s) : 0)",
             status.isCurrent ? isoDay(SubscriptionMath.nextRenewal(s, now: now, calendar: calendar), calendar) : "", isoDay(s.startDate, calendar), L(s.category), s.paymentNote, s.account ?? "", s.url ?? "", s.notes]
        }
        // The byte order mark makes Excel read Chinese correctly.
        return "\u{FEFF}" + ([header] + rows).map { $0.map(field).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
    }

    /// Quoted when needed; a leading formula character is neutralised so a spreadsheet shows it as text.
    static func field(_ raw: String) -> String {
        var s = raw
        if let first = s.first, "=+-@\t\r".contains(first), Decimal(string: s) == nil { s = "'" + s }
        guard s.contains(where: { "\",\r\n".contains($0) || $0.isNewline }) else { return s }
        return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    // MARK: iCalendar

    /// All-day events for the coming year with the reminders of each subscription. Every date is
    /// written out, so month-end billing stays right in any calendar app.
    public static func calendar(_ subs: [Subscription], now: Date, calendar: Calendar = .current) -> String {
        let today = calendar.startOfDay(for: now)
        let end = calendar.date(byAdding: .year, value: 1, to: today) ?? today
        var lines = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//NEXUS//Subscriptions//EN", "CALSCALE:GREGORIAN", "X-WR-CALNAME:" + escape(L("Subscriptions"))]
        for c in SubscriptionMath.charges(subs, from: today, to: end, now: now, calendar: calendar) where !c.isPaid {
            let s = c.subscription
            let price = NXFormat.currency(c.amount, code: c.currency)
            lines += ["BEGIN:VEVENT", "UID:\(s.id.uuidString)-\(compactDay(c.date, calendar))@nexus", "DTSTAMP:" + stamp(now),
                      "DTSTART;VALUE=DATE:" + compactDay(c.date, calendar),
                      "DTEND;VALUE=DATE:" + compactDay(calendar.date(byAdding: .day, value: 1, to: c.date) ?? c.date, calendar),
                      "SUMMARY:" + escape(c.isExpiry ? L("%@ expires (%@)", s.name, price) : "\(s.name) \(price)"),
                      "DESCRIPTION:" + escape([s.plan, s.cycle.title, s.paymentNote].filter { !$0.isEmpty }.joined(separator: " · ")), "TRANSP:TRANSPARENT"]
            for days in s.reminderDays {
                lines += ["BEGIN:VALARM", "ACTION:DISPLAY", "DESCRIPTION:" + escape(s.name), "TRIGGER:" + (days == 0 ? "PT9H" : "-P\(days - 1)DT15H"), "END:VALARM"]
            }
            lines.append("END:VEVENT")
        }
        lines.append("END:VCALENDAR")
        return lines.map(fold).joined(separator: "\r\n") + "\r\n"
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: ";", with: "\\;").replacingOccurrences(of: ",", with: "\\,")
            .replacingOccurrences(of: "\r\n", with: "\\n").replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\r", with: "\\n")
    }

    /// Lines longer than 75 bytes continue on the next one after a space (RFC 5545).
    static func fold(_ line: String) -> String {
        var out = "", width = 0
        for ch in line {
            let n = String(ch).utf8.count
            if width + n > 74 {
                out += "\r\n "
                width = 1
            }
            out.append(ch)
            width += n
        }
        return out
    }

    private static func parts(_ d: Date, _ cal: Calendar) -> (Int, Int, Int) {
        let c = cal.dateComponents([.year, .month, .day], from: d)
        return (c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private static func isoDay(_ d: Date, _ cal: Calendar) -> String {
        let (y, m, day) = parts(d, cal)
        return String(format: "%04d-%02d-%02d", y, m, day)
    }

    private static func compactDay(_ d: Date, _ cal: Calendar) -> String { isoDay(d, cal).replacingOccurrences(of: "-", with: "") }

    private static func stamp(_ d: Date) -> String {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let c = utc.dateComponents([.hour, .minute, .second], from: d)
        return compactDay(d, utc) + String(format: "T%02d%02d%02dZ", c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
    }
}
