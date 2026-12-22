import Foundation

/// Turns one typed or pasted line into a subscription: "ChatGPT Plus 20美元 每月26号",
/// "Netflix $15.49/mo", "iCloud 21元 4人均摊", "1Password yearly 36 USD trial until Jan 5".
/// Whatever is missing keeps a sensible default and is easy to change afterwards.
public struct SubscriptionCapture: Equatable, Sendable {
    public var name = ""
    public var plan = ""
    /// nil when no amount was found.
    public var price: Decimal?
    public var currency: String
    public var cycle: BillingCycle = .monthly
    public var share: CostShare?
    public var trialEnds: Date?
    public var nextRenewal: Date
    public var startDate: Date
    public var autoRenew = true
    public var service: KnownService?
    /// What was actually stated, so the preview can tell facts from defaults.
    public var hasDate = false
    /// The day that was stated: the next charge, or the first one when it lies in the past.
    private var date: Date?
    public var hasCycle = false

    public init(_ raw: String, defaultCurrency: String, now: Date, calendar: Calendar = .current) {
        currency = defaultCurrency
        let today = calendar.startOfDay(for: now)
        nextRenewal = today
        startDate = today
        var text = TextScan.tidy(raw.folding(options: .widthInsensitive, locale: Locale(identifier: "en_US_POSIX")))

        func take(_ pattern: String) -> TextScan.Match? {
            guard let m = TextScan.first(pattern, in: text) else { return nil }
            text = TextScan.removing(m.range, from: text)
            return m
        }

        // Shared plans.
        if let m = take(#"(\d{1,2}|[两三四五六七八九十])\s*(?:个)?人\s*(?:均摊|平摊|分摊|平分|拼车|合租|合购|共享|共用|AA)"#) ?? take(#"(?:均摊|平摊|分摊|AA)\s*(\d{1,2})\s*人"#)
            ?? take(#"\b(?:split|shared)\s*(?:by|with|between|among|in)?\s*(\d{1,2})(?:\s*(?:people|ways))?\b"#),
           let n = TextScan.number(m.groups[1]), n >= 2 {
            share = .split(n)
        }

        // Free trials: a length, or a day it lasts until.
        if let m = take(#"(?:免费)?试用\s*(\d{1,3})\s*(天|周|个月|月)"#) ?? take(#"(\d{1,3})\s*(天|周|个月|月)\s*(?:免费)?试用"#)
            ?? take(#"\b(\d{1,3})[\s\-]*(day|week|month)s?\s*(?:free\s*)?trial\b"#)
            ?? take(#"\bfree\s+(?:trial\s+)?for\s+(\d{1,3})\s*(day|week|month)s?\b"#), let n = m.int(1) {
            let unit = m.groups[2]?.lowercased() ?? ""
            trialEnds = ["天", "day"].contains(unit) ? calendar.date(byAdding: .day, value: n, to: today)
                : ["周", "week"].contains(unit) ? calendar.date(byAdding: .day, value: 7 * n, to: today) : calendar.date(byAdding: .month, value: n, to: today)
        } else if let m = TextScan.first(#"(?:免费)?试用\s*期?\s*(?:到|至|截止)?|\b(?:free\s+)?trial\s*(?:until|till|ends?)?(?:\s+on)?\b"#, in: text) {
            // The day may follow or lead: "试用到1月5日", "1月5日试用结束".
            let tail = String(text[m.range.upperBound...])
            let found = NaturalDate.extract(tail, now: now, calendar: calendar, anywhere: true)
            trialEnds = found?.date ?? calendar.date(byAdding: .day, value: 7, to: today)
            text = TextScan.tidy(String(text[..<m.range.lowerBound]) + " " + (found?.remainder ?? tail))
        }

        if take(#"(?:不|非|关闭)自动续(?:费|订)|手动续(?:费|订)|\bno auto[\s\-]*renew(?:al)?\b|\bmanual(?:ly)?\b"#) != nil { autoRenew = false }
        _ = take(#"自动续(?:费|订)|连续包(?=[月季年])|\bauto[\s\-]*renew(?:s|al)?\b"#)

        // Price with its currency comes first: it is the one number that cannot be anything else.
        let signs = ["US$": "USD", "HK$": "HKD", "NT$": "TWD", "S$": "SGD", "$": "USD", "¥": "CNY", "￥": "CNY", "€": "EUR", "£": "GBP", "₺": "TRY", "₩": "KRW"]
        let words = ["美元": "USD", "美金": "USD", "刀": "USD", "人民币": "CNY", "块钱": "CNY", "元": "CNY", "块": "CNY", "RMB": "CNY", "欧元": "EUR", "英镑": "GBP", "日元": "JPY",
                     "港币": "HKD", "港元": "HKD", "新台币": "TWD", "台币": "TWD", "里拉": "TRY", "韩元": "KRW", "新加坡元": "SGD", "新币": "SGD"]
        let amount = #"(\d{1,3}(?:,\d{3})+(?:\.\d{1,2})?|\d+(?:\.\d{1,2})?)"#
        let names = (words.keys.sorted { $0.count > $1.count } + MoneyInput.codes).joined(separator: "|")
        func decimal(_ s: String?) -> Decimal? { s.flatMap { Decimal(string: $0.replacingOccurrences(of: ",", with: ""), locale: Locale(identifier: "en_US_POSIX")) } }
        if let m = take(#"(US\$|HK\$|NT\$|S\$|[$¥￥€£₺₩])\s*"# + amount) {
            price = decimal(m.groups[2])
            currency = signs[(m.groups[1] ?? "").uppercased()] ?? currency
            // "¥" is also the yen: keep it when that is what the user works in.
            if m.groups[1] == "¥", defaultCurrency == "JPY" { currency = "JPY" }
        } else if let m = take(amount + #"\s*("# + names + #")(?![A-Za-z])"#) {
            price = decimal(m.groups[1])
            currency = words[(m.groups[2] ?? "").uppercased()] ?? words[m.groups[2] ?? ""] ?? (m.groups[2] ?? "").uppercased()
        } else if let m = take(#"(?<![A-Za-z])("# + (MoneyInput.codes + ["RMB"]).joined(separator: "|") + #")\s*"# + amount) {
            price = decimal(m.groups[2])
            let code = (m.groups[1] ?? "").uppercased()
            currency = words[code] ?? code
        }

        // How often.
        let cycles: [(String, BillingCycle)] = [
            (#"每半年|半年付|半年一次|/\s*半年|\b(?:semi[\s\-]?annual(?:ly)?|every 6 months|half[\s\-]?yearly)\b"#, .semiannual),
            (#"每(?:个)?季度?|季付|包季|季度|/\s*季度?|\b(?:quarterly|every 3 months|per quarter)\b"#, .quarterly),
            (#"每年|年付|包年|一年|年费|/\s*年|(?<=\s)年$|/\s*(?:yr|year)\b|\b(?:yearly|annual(?:ly)?|per year|a year)\b"#, .yearly),
            (#"每(?:个)?月|月付|包月|一个月|月费|/\s*月|(?<=\s)月$|/\s*mo(?:nth)?\b|\b(?:monthly|per month|a month)\b"#, .monthly),
            (#"每(?:周|星期)|周付|包周|/\s*周|/\s*(?:wk|week)\b|\b(?:weekly|per week|a week)\b"#, .weekly),
        ]
        if let m = take(#"每\s*(\d{1,4})\s*天|\bevery\s+(\d{1,4})\s+days\b"#), let n = m.int(1) ?? m.int(2), n > 0 {
            cycle = .customDays(n)
            hasCycle = true
        } else if let hit = cycles.first(where: { TextScan.first($0.0, in: text) != nil }) {
            // "每周五" and "每月26号" keep their day for the date below.
            let pattern = hit.0.replacingOccurrences(of: "每(?:周|星期)|", with: "每(?=周|星期)|")
            // Said twice ("¥15 每月 每月3号") still means once.
            while take(pattern) != nil {}
            cycle = hit.1
            hasCycle = true
        }

        if trialEnds != nil { _ = take(#"(?:^|(?<=[\s,，]))(?:之后|以后|然后|后|then|after(?:\s+that|wards)?)(?=[\s,，]|$)"#) }

        // The remaining date is the next charge, or the first one when it lies in the past.
        if let found = NaturalDate.extract(text, now: now, calendar: calendar, anywhere: true) {
            text = found.remainder
            hasDate = true
            date = found.date
        }
        (startDate, nextRenewal) = Self.dates(date, cycle: cycle, now: now, calendar: calendar)
        if let trialEnds {
            startDate = today
            nextRenewal = trialEnds
        }

        // Last resort for the price: a bare number, the last one ("Office 365 99").
        if price == nil, let m = TextScan.all(#"(?<![\w.])\#(amount)(?![\w.%])"#, in: text).last, m.range.lowerBound != text.startIndex {
            price = decimal(m.groups[1])
            text = TextScan.removing(m.range, from: text)
        }

        text = TextScan.tidy(TextScan.first(#"(?:续费|扣费|扣款|到期|订阅|会员费|\brenews?(?:\s+on)?|\bon|\bnext|\bfrom)\s*$"#, in: text).map { TextScan.removing($0.range, from: text) } ?? text)
        if let (known, rest) = ServiceCatalog.match(text) {
            service = known
            name = known.name
            plan = rest
        } else {
            name = text
        }
    }

    private static func dates(_ stated: Date?, cycle: BillingCycle, now: Date, calendar: Calendar) -> (start: Date, next: Date) {
        let today = calendar.startOfDay(for: now)
        guard let stated else { return (today, cycle.advance(today, calendar: calendar)) }
        return stated < today ? (stated, SubscriptionMath.upcomingDate(from: stated, cycle: cycle, now: now, calendar: calendar))
            : (cycle.advance(stated, by: -1, calendar: calendar), stated)
    }

    /// The same line read with another cycle, which moves the dates that were worked out from it.
    public func billed(_ other: BillingCycle, now: Date, calendar: Calendar = .current) -> SubscriptionCapture {
        var copy = self
        copy.cycle = other
        if trialEnds == nil { (copy.startDate, copy.nextRenewal) = Self.dates(date, cycle: other, now: now, calendar: calendar) }
        return copy
    }

    /// - Parameter existing: categories already in use, preferred over the built-in English key.
    public func subscription(existing: [String] = []) -> Subscription {
        let category = service?.category ?? "Other"
        // The same name always gets the same colour.
        let tint = NodeTint.allCases[name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF } % NodeTint.allCases.count]
        return Subscription(name: name, symbol: service?.symbol ?? "app.badge", tint: tint, plan: plan, price: price ?? 0, currency: currency, cycle: cycle,
                            category: existing.first { $0 == L(category) } ?? category, startDate: startDate, nextRenewal: nextRenewal, autoRenew: autoRenew,
                            reminderDays: cycle.isLong || !autoRenew ? [14, 3] : [3], trialEnds: trialEnds, share: share, url: service?.url)
    }

    /// One subscription per non-empty line of a pasted list.
    public static func lines(_ text: String, defaultCurrency: String, now: Date, calendar: Calendar = .current) -> [SubscriptionCapture] {
        text.split(whereSeparator: \.isNewline).map { String($0).replacingOccurrences(of: "\t", with: " ") }
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .prefix(200)
            .map { SubscriptionCapture($0, defaultCurrency: defaultCurrency, now: now, calendar: calendar) }
    }
}
