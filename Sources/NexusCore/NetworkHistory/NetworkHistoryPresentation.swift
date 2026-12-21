import Foundation

// Words for the page's first line and for what happened. Every sentence states what was measured
// or reported; none names a cause.

extension NetworkSeries.LinkState {
    public var title: String {
        switch self {
        case .wifi: NetworkInterfaceKind.wifi.title
        case .wired: NetworkInterfaceKind.wiredEthernet.title
        case .cellular: NetworkInterfaceKind.cellular.title
        case .other: NetworkInterfaceKind.other.title
        case .offline: L("Not connected")
        case .asleep: L("Asleep")
        }
    }
}

/// The page's first line: how the network is right now, in a few words.
public struct NetworkVerdict: Sendable, Equatable {
    public enum Level: Sendable, Equatable { case good, attention, problem, neutral, paused }

    public var title: String
    public var level: Level

    /// The first that applies: not connected or asleep; internet not answering; internet slow;
    /// router slow; weak Wi-Fi signal; otherwise good (or just connected while checks are off).
    public init(_ s: NetworkSnapshot, quality q: NetworkQualitySummary) {
        let overview = NetworkOverview(s)
        switch overview.status {
        case .asleep: (title, level) = (L("Mac is asleep"), .paused)
        case .waiting, .waking: (title, level) = (L("Waiting for the system"), .paused)
        case .disconnected: (title, level) = (L("Not connected"), .neutral)
        case .connected:
            if let st = q.internet.stats, st.attempts > 0, st.answered == 0 {
                (title, level) = (L("Internet not answering"), .problem)
            } else if let g = q.internet.grade, g < .good {
                (title, level) = (g == .degraded ? L("Internet is slow") : L("Internet is a little slow"), g == .degraded ? .problem : .attention)
            } else if let g = q.router.grade, g < .good {
                (title, level) = (L("Router responds slowly"), .attention)
            } else if let signal = overview.signal, signal < .fair {
                (title, level) = (L("Wi-Fi signal is weak"), .attention)
            } else if q.internet.grade == .good {
                (title, level) = (L("Network is good"), .good)
            } else {
                // Not measured (checks off, or still measuring): connected says nothing about quality.
                (title, level) = (L("Connected"), .neutral)
            }
        }
    }
}

extension NetworkEpisode {
    /// The English key of `title`, for events that are translated when shown.
    public var titleKey: String {
        switch kind {
        case .offline: "No connection"
        case .noInternet: "Internet not answering"
        case .slowInternet: "Internet slow"
        case .slowRouter: "Router slow to respond"
        case .weakSignal: "Weak Wi-Fi signal"
        case .switched, .tunnel: "Network changed"
        }
    }

    public var title: String {
        switch kind {
        case .offline, .noInternet, .slowInternet, .slowRouter, .weakSignal: L(titleKey)
        case .switched(let to, let metered):
            switch to {
            case .wired: L("Switched to a wired network")
            case .cellular: L("Switched to cellular")
            case .wifi: metered ? L("Switched to a metered Wi-Fi network") : L("Switched to Wi-Fi")
            default: L("Switched connection")
            }
        case .tunnel(let on): on ? L("Default route now via a tunnel interface") : L("Default route no longer via a tunnel interface")
        }
    }

    /// The measured figures, when there are any.
    public var detail: String? {
        switch kind {
        case .offline: link.map { L("Was on %@", $0.title) }
        case .noInternet: L("No reference answered")
        case .slowInternet(let peak), .slowRouter(let peak):
            L("Median %@, highest %@", NXFormat.milliseconds(median), NXFormat.milliseconds(peak))
        case .weakSignal(let weakest): L("Weakest %@ dBm", String(Int(weakest.rounded())))
        case .switched, .tunnel: nil
        }
    }

    public var symbol: String {
        switch kind {
        case .offline: "wifi.slash"
        case .noInternet: "network.slash"
        case .slowInternet: "tortoise"
        case .slowRouter: "wifi.router"
        case .weakSignal: "wifi.exclamationmark"
        case .switched: "arrow.left.arrow.right"
        case .tunnel: "lock.shield"
        }
    }
}

extension NetworkFact {
    /// Inspector facts for one episode, with the rule that found it.
    public static func facts(for e: NetworkEpisode, now: Date) -> [NetworkFact] {
        var out = [NetworkFact("e-time", L("When"), e.kind.isSpan ? NXFormat.dayTimeSpan(e.start, e.end, now: now) : NXFormat.dayTime(e.start, now: now))]
        if e.kind.isSpan { out.append(NetworkFact("e-duration", L("Duration"), NXFormat.seconds(e.duration))) }
        if let link = e.link {
            out.append(NetworkFact("e-link", L("Connection"), [link.title, e.metered ? L("Metered") : nil].compactMap { $0 }.joined(separator: " · ")))
        }
        switch e.kind {
        case .offline:
            out[0].note = L("Time without a usable connection; sleep is not counted. Turning Wi-Fi off or unplugging a cable is recorded here too, so this is not necessarily a fault.")
        case .noInternet:
            out[0].note = L("Connected, but none of the reference targets answered for at least a minute.")
        case .slowInternet(let peak), .slowRouter(let peak):
            let lane: QualityLane = if case .slowRouter = e.kind { .router } else { .internet }
            out.append(NetworkFact("e-median", L("Median latency"), NXFormat.milliseconds(e.median)))
            out.append(NetworkFact("e-peak", L("Highest minute"), NXFormat.milliseconds(peak),
                                   note: L("Recorded when at least 3 minutes in a row are graded degraded. ") + QualityGrade.scale(lane)))
        case .weakSignal(let weakest):
            out.append(NetworkFact("e-weakest", L("Weakest signal"), "\(Int(weakest.rounded())) dBm",
                                   note: L("Recorded when the signal stays below −70 dBm for at least 5 minutes. ") + SignalLevel.scale))
        case .switched, .tunnel:
            out[0].note = L("A change of network, not a fault.")
        }
        return out
    }
}

extension NXFormat {
    /// "Today 20:12", "Yesterday 14:03", "Fri 09:41".
    public static func dayTime(_ date: Date, now: Date) -> String {
        let time = date.formatted(Date.FormatStyle(locale: NXLocalization.shared.locale).hour().minute())
        let cal = Calendar.current
        if cal.isDate(date, inSameDayAs: now) { return L("Today %@", time) }
        if let y = cal.date(byAdding: .day, value: -1, to: now), cal.isDate(date, inSameDayAs: y) { return L("Yesterday %@", time) }
        return date.formatted(Date.FormatStyle(locale: NXLocalization.shared.locale).weekday(.abbreviated)) + " " + time
    }

    /// "Today 20:12–20:43"; the end gets its own day when it differs.
    public static func dayTimeSpan(_ start: Date, _ end: Date, now: Date) -> String {
        let style = Date.FormatStyle(locale: NXLocalization.shared.locale).hour().minute()
        let tail = Calendar.current.isDate(start, inSameDayAs: end) ? end.formatted(style) : dayTime(end, now: now)
        return "\(dayTime(start, now: now))–\(tail)"
    }
}
