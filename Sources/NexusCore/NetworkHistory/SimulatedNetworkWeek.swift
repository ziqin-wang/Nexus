import Foundation

/// A fictional week of minute records for the preview and tests: weekdays at home, on a phone
/// hotspot and at the office, weekends mostly at home, asleep at night. Each day may bring an
/// outage, an evening slowdown, a weak-signal spell or a hotspot with no internet; the last day
/// always has an outage and an evening slowdown. Deterministic for a given range.
public enum SimulatedNetworkWeek {
    enum Place { case home, hotspot, office, asleep }

    private static let weekday: [(Int, Place)] = [(0, .home), (40, .asleep), (450, .home), (515, .hotspot), (540, .asleep), (552, .office),
                                                  (725, .asleep), (790, .office), (1110, .asleep), (1150, .home)]
    private static let weekend: [(Int, Place)] = [(0, .home), (70, .asleep), (560, .home), (760, .asleep), (840, .hotspot), (960, .home)]

    private struct Day {
        var outage: (start: Int, minutes: Double)?
        var slow: ClosedRange<Int>?
        var weak: ClosedRange<Int>?
        var noInternet: ClosedRange<Int>?
        var tunnel: ClosedRange<Int>?
    }

    public static func minutes(from start: Date, to end: Date, calendar: Calendar = .current) -> [NetworkMinute] {
        var out: [NetworkMinute] = []
        let lastDay = calendar.startOfDay(for: end.addingTimeInterval(-1))
        var days: [Date: Day] = [:]
        var t = Date(timeIntervalSince1970: (start.timeIntervalSince1970 / 60).rounded(.up) * 60)
        while t < end {
            let dayStart = calendar.startOfDay(for: t)
            let minute = Int(t.timeIntervalSince(dayStart) / 60)
            let isWeekend = calendar.isDateInWeekend(t)
            let day = days[dayStart] ?? plan(dayStart, weekend: isWeekend, forced: dayStart == lastDay)
            days[dayStart] = day
            out.append(record(t, minute: minute, place: place(minute, weekend: isWeekend), day: day))
            t = t.addingTimeInterval(60)
        }
        return out
    }

    private static func place(_ minute: Int, weekend: Bool) -> Place {
        (weekend ? self.weekend : weekday).last { $0.0 <= minute }!.1
    }

    private static func plan(_ day: Date, weekend: Bool, forced: Bool) -> Day {
        let seed = UInt64(bitPattern: Int64(day.timeIntervalSince1970 / 86_400))
        func n(_ i: Int64) -> Double { Noise.lattice(0xDA7 ^ seed, i) }
        var d = Day()
        if forced || n(1) < 0.45 {
            let start = weekend ? 980 + Int(n(2) * 200) : (n(3) < 0.5 ? 600 + Int(n(4) * 100) : 1180 + Int(n(5) * 120))
            d.outage = (start, 1 + (n(6) * 3).rounded(.down) + 0.4)
        }
        if forced || n(7) < 0.55 {
            let s = 1205 + Int(n(8) * 60)
            d.slow = s...(s + 16 + Int(n(9) * 24))
        }
        if n(10) < 0.3 {
            let s = 1170 + Int(n(11) * 200)
            d.weak = s...(s + 8 + Int(n(12) * 12))
        }
        if n(13) < 0.25 {
            let s = (weekend ? 860 : 520) + Int(n(14) * 12)
            d.noInternet = s...(s + 1)
        }
        if n(15) < 0.6 {
            let s = 1250 + Int(n(16) * 40)
            d.tunnel = s...(s + 50 + Int(n(17) * 60))
        }
        return d
    }

    private static func record(_ t: Date, minute: Int, place: Place, day: Day) -> NetworkMinute {
        let i = Int64(t.timeIntervalSince1970 / 60)
        func n(_ salt: UInt64) -> Double { Noise.lattice(0x3EEC ^ salt, i) }

        if place == .asleep {
            var m = NetworkMinute(start: t, link: .asleep)
            m.asleepSeconds = 60
            return m
        }
        var m = NetworkMinute(start: t, link: place == .office ? .wired : .wifi)
        m.metered = place == .hotspot
        m.viaTunnel = place == .home && (day.tunnel?.contains(minute) ?? false)

        if let o = day.outage, minute >= o.start, Double(minute) < Double(o.start) + o.minutes {
            m.offlineSeconds = min(60, (Double(o.start) + o.minutes - Double(minute)) * 60)
            if m.offlineSeconds >= 30 { m.link = .offline }
            if m.offlineSeconds >= 60 { return m }
        }

        var (router, internet, loss): (Double, Double, Double) = switch place {
        case .office: (0.6, 9, 0)
        case .hotspot: (7, 46, 0.02)
        default: (2.5, 17, 0.005)
        }
        if minute >= 1140 { internet *= 1.15 }
        if m.viaTunnel { internet += 32 }
        var rssi: Double? = place == .office ? nil : (place == .hotspot ? -47 : -56) + (n(1) - 0.5) * 6
        if place == .home, day.weak?.contains(minute) ?? false {
            rssi = -78 + (n(2) - 0.5) * 4
            router *= 28
            internet += 45
            loss = 0.1
        }
        if place == .home, day.slow?.contains(minute) ?? false {
            internet *= 7 + 3 * n(3)
            loss = max(loss, 0.04)
        }
        m.rssi = rssi

        let checks = m.metered ? 2 : 6
        func lane(_ base: Double, _ salt: UInt64, spread: Double) -> NetworkMinute.Lane {
            let missed = Int((Double(checks) * loss + n(salt)).rounded(.down))
            let spike = n(salt + 1) > 0.97 ? 2.5 : 1
            return NetworkMinute.Lane(checks: checks, answered: checks - min(checks, missed),
                                      median: base * (1 + spread * (n(salt + 2) - 0.4)) * spike)
        }
        m.router = lane(router, 10, spread: 0.6)
        m.internet = lane(internet, 20, spread: 0.3)
        if place == .hotspot, day.noInternet?.contains(minute) ?? false {
            m.internet = NetworkMinute.Lane(checks: checks, answered: 0, median: nil)
        }

        let rate: Double = switch place {
        case .office: 40_000 + 700_000 * pow(n(30), 8)
        case .hotspot: 12_000 + 160_000 * pow(n(30), 6)
        default: (minute >= 1140 ? 90_000 : 30_000) + 1_000_000 * pow(n(30), 8)
        }
        let online = (60 - m.offlineSeconds) / 60
        m.received = rate * 60 * online
        m.sent = m.received * (0.08 + 0.1 * n(31))
        return m
    }
}
