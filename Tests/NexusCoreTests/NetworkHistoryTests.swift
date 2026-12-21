import Foundation
import Testing
@testable import NexusCore

// Phase 2C: minute history, what happened, period summaries, the verdict. Fictional data only.

private let t0 = Date(timeIntervalSince1970: 1_800_000_000) // a whole minute

private func minute(_ i: Int, _ link: NetworkSeries.LinkState? = .wifi, internet: Double? = 20, router: Double? = 3,
                    checks: Int = 6, answered: Int? = nil, offline: Double = 0, rssi: Double? = -55,
                    tunnel: Bool = false, metered: Bool = false, bytes: Double = 60_000) -> NetworkMinute {
    var m = NetworkMinute(start: t0.addingTimeInterval(Double(i) * 60), link: link)
    m.offlineSeconds = offline
    if link == .asleep { m.asleepSeconds = 60 }
    guard link?.isConnected ?? false else { return m }
    m.internet = internet.map { NetworkMinute.Lane(checks: checks, answered: answered ?? checks, median: $0) }
        ?? NetworkMinute.Lane(checks: checks, answered: 0, median: nil)
    m.router = router.map { NetworkMinute.Lane(checks: checks, answered: checks, median: $0) }
    m.rssi = link == .wifi ? rssi : nil
    m.viaTunnel = tunnel
    m.metered = metered
    m.received = bytes
    m.sent = bytes / 10
    return m
}

private func kinds(_ e: [NetworkEpisode]) -> [String] { e.map(\.kind.key) }

@Suite("网络历史：分钟记录与聚合")
struct NetworkHistoryStoreTests {
    @Test("只追加更晚的分钟，按时间范围查找，超过保留期的被裁掉")
    func appendAndQuery() {
        var h = NetworkHistory()
        for i in 0..<10 { h.append(minute(i)) }
        h.append(minute(5))
        #expect(h.minutes.count == 10)
        #expect(h.minutes(in: t0.addingTimeInterval(120)...t0.addingTimeInterval(300)).map(\.start) == (2...4).map { t0.addingTimeInterval(Double($0) * 60) })
        h.append(minute(Int(NetworkHistory.retention / 60) + 200))
        #expect(h.minutes.count == 1)
    }

    @Test("分桶：连接取多数，延迟取各分钟中位数的中位数，流量相加")
    func buckets() {
        let h = NetworkHistory([minute(0, internet: 10), minute(1, internet: 30), minute(2, .wired, internet: 20, rssi: nil), minute(3, .asleep), minute(4, .asleep)])
        let b = h.buckets(in: t0...t0.addingTimeInterval(300), size: 180)
        #expect(b.count == 2)
        #expect(b[0].link == .wifi && b[0].internet == 20 && b[0].received == 180_000 && b[0].internetChecks == 18)
        #expect(b[1].link == .asleep && b[1].internet == nil)
    }
}

@Suite("网络历史：发生了什么")
struct NetworkEpisodeTests {
    @Test("断开：按实际断开秒数计时，间隔一分钟内合并，睡眠不算断开")
    func offline() {
        let ms = [minute(0), minute(1, .offline, offline: 40), minute(2), minute(3, .offline, offline: 60), minute(4),
                  minute(5, .asleep), minute(6, .asleep), minute(7)]
        let e = NetworkEpisodes.find(in: ms)
        let outages = e.filter { $0.kind == .offline }
        #expect(outages.count == 1)
        #expect(outages[0].duration == 100)
        #expect(outages[0].link == .wifi)
        #expect(outages[0].start == t0.addingTimeInterval(60) && outages[0].end == t0.addingTimeInterval(240))
    }

    @Test("变慢：连续 3 分钟较差才记录，3 分钟内的短暂恢复合并；2 分钟不记录")
    func slow() {
        var ms = (0..<20).map { minute($0) }
        for i in [2, 3, 4, 6, 7] { ms[i] = minute(i, internet: 200) }
        for i in [12, 13] { ms[i] = minute(i, internet: 300) }
        let slow = NetworkEpisodes.find(in: ms).filter { if case .slowInternet = $0.kind { true } else { false } }
        #expect(slow.count == 1)
        #expect(slow[0].start == t0.addingTimeInterval(120) && slow[0].end == t0.addingTimeInterval(480))
        #expect(slow[0].kind == .slowInternet(peak: 200) && slow[0].median == 200)

        // A fifth of checks unanswered is degraded too, however fast.
        let lossy = (0..<4).map { minute($0, internet: 10, answered: 4) }
        #expect(kinds(NetworkEpisodes.find(in: lossy)) == ["slowInternet"])
    }

    @Test("互联网无应答、路由器慢、信号弱各自独立记录")
    func otherSpans() {
        var ms = (0..<12).map { minute($0) }
        ms[1] = minute(1, internet: nil)
        for i in 4...6 { ms[i] = minute(i, router: 90) }
        for i in 6...10 { ms[i] = minute(i, router: i == 6 ? 90 : 3, rssi: -78) }
        let e = NetworkEpisodes.find(in: ms)
        #expect(kinds(e) == ["noInternet", "slowRouter", "weakSignal"])
        #expect(e[2].kind == .weakSignal(weakest: -78))
        // Four minutes of weak signal are not enough.
        #expect(NetworkEpisodes.find(in: (0..<4).map { minute($0, rssi: -80) }).isEmpty)
    }

    @Test("网络切换：连接类型或计费状态变化、隧道路由变化；中间的断开和睡眠不算切换")
    func switches() {
        let ms = [minute(0), minute(1, .asleep), minute(2, .wired, rssi: nil), minute(3, .wired, rssi: nil, tunnel: true),
                  minute(4, .offline, offline: 60), minute(5, .wired, rssi: nil, tunnel: true), minute(6, metered: true)]
        let e = NetworkEpisodes.find(in: ms).filter { !$0.kind.isSpan }
        #expect(e.map(\.kind) == [.switched(to: .wired, metered: false), .tunnel(on: true), .switched(to: .wifi, metered: true), .tunnel(on: false)])
        #expect(e.allSatisfy { !$0.kind.isProblem })
    }
}

@Suite("网络历史：时段摘要与范围")
struct NetworkPeriodTests {
    @Test("在线比例不含睡眠；断开与变慢分别计数；中位数只用已连接的分钟")
    func period() {
        var ms = (0..<10).map { minute($0, internet: 20) }
        ms[1] = minute(1, .offline, offline: 30)
        ms[8] = minute(8, .asleep)
        ms[9] = minute(9, .asleep)
        for i in 4...6 { ms[i] = minute(i, internet: 400) }
        let p = NetworkPeriod(ms, episodes: NetworkEpisodes.find(in: ms))
        #expect(p.awake == 480)
        #expect(p.offline == 30)
        #expect(p.onlineShare == 450.0 / 480)
        #expect(p.outages == 1 && p.problems == 1 && p.problemTime == 180)
        #expect(p.internetMedian == 20)
        #expect(p.received == 7 * 60_000)
        #expect(NetworkPeriod([], episodes: []).onlineShare == nil)
    }

    @Test("范围：点的间隔随范围变化，连接色带合并，睡眠区间与未应答标记")
    func range() {
        #expect(NetworkRange.bucketSize(for: 3_600) == 60)
        #expect(NetworkRange.bucketSize(for: 86_400) == 300)
        #expect(NetworkRange.bucketSize(for: 604_800) == 1_800)
        var ms = (0..<30).map { minute($0) }
        for i in 10..<15 { ms[i] = minute(i, .asleep) }
        ms[20] = minute(20, internet: 30, answered: 3)
        let r = NetworkRange(NetworkHistory(ms), domain: t0...t0.addingTimeInterval(1_800))
        #expect(r.bands.map(\.state) == [.wifi, .asleep, .wifi])
        #expect(r.sleeps == [t0.addingTimeInterval(600)...t0.addingTimeInterval(900)])
        #expect(r.misses == [t0.addingTimeInterval(20 * 60 + 30)])
        #expect(r.internet.count == 25 && r.download.count == 25)
        #expect(r.download.first?.value == 1_000)

        let cells = NetworkRange.strip(NetworkHistory(ms), domain: t0...t0.addingTimeInterval(1_800), count: 6)
        #expect(cells == [.graded(.good), .graded(.good), .asleep, .graded(.good), .graded(.fair), .graded(.good)])
    }

    @Test("模拟的一周：确定、夜里睡眠、最后一天有断开和晚间变慢")
    func simulatedWeek() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try #require(TimeZone(identifier: "Asia/Shanghai"))
        let end = try #require(cal.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 23, minute: 30)))
        let start = end.addingTimeInterval(-7 * 86_400)
        let a = SimulatedNetworkWeek.minutes(from: start, to: end, calendar: cal)
        let b = SimulatedNetworkWeek.minutes(from: start, to: end, calendar: cal)
        #expect(a == b)
        #expect(a.count == 7 * 1_440)
        let threeAM = a.filter { cal.component(.hour, from: $0.start) == 3 }
        #expect(threeAM.allSatisfy { $0.link == .asleep })
        let lastDay = a.filter { cal.isDate($0.start, inSameDayAs: end) }
        let e = NetworkEpisodes.find(in: lastDay)
        #expect(e.contains { $0.kind == .offline })
        #expect(e.contains { if case .slowInternet = $0.kind { true } else { false } })
        let period = NetworkPeriod(a, episodes: NetworkEpisodes.find(in: a))
        #expect((period.onlineShare ?? 0) > 0.99)
        #expect(period.received > 1e9 && period.received < 1e11)
    }
}

@Suite("网络历史：记录器与结论")
@MainActor
struct NetworkHistoryRecorderTests {
    @Test("记录器按分钟收拢：连接时长、睡眠、断开秒数、检测结果和流量")
    func recorder() {
        let store = NetworkObservationStore(mode: .simulation)
        let checker = NetworkQualityChecker(store: store, prober: SimulatedQualityProber(), isSimulated: true)
        let recorder = NetworkHistoryRecorder(store: store, quality: checker)
        var sim = SimulatedNetwork(place: .homeWiFi, seed: 2)
        for r in sim.refresh() { store.ingest(r, delivery: .read, at: t0) }
        for i in 1...5 { for r in sim.refresh() { store.ingest(r, delivery: .read, at: t0.addingTimeInterval(Double(i) * 10)) } }
        checker.record(QualityRound(at: t0.addingTimeInterval(10), epoch: store.snapshot.epoch, router: .answered(ms: 4), targets: [.answered(ms: 30), .noAnswer]))
        checker.record(QualityRound(at: t0.addingTimeInterval(20), epoch: store.snapshot.epoch, router: .noAnswer, targets: [.noAnswer, .noAnswer]))
        for s in sim.perform(.disconnect) { store.ingest(s.reading, at: t0.addingTimeInterval(75 + s.delay)) }
        for s in sim.perform(.join(.homeWiFi)) { store.ingest(s.reading, at: t0.addingTimeInterval(95 + s.delay)) }
        for s in sim.perform(.sleep) { store.ingest(s.reading, at: t0.addingTimeInterval(150 + s.delay)) }
        recorder.catchUp(to: t0.addingTimeInterval(240))

        let ms = recorder.history.minutes
        #expect(ms.count == 4)
        #expect(ms[0].link == .wifi && ms[0].offlineSeconds == 0)
        #expect(ms[0].internet == NetworkMinute.Lane(checks: 2, answered: 1, median: 30))
        #expect(ms[0].router == NetworkMinute.Lane(checks: 2, answered: 1, median: 4))
        #expect(ms[0].rssi != nil && ms[0].received > 0)
        #expect(abs(ms[1].offlineSeconds - 20) < 5)
        #expect(ms[2].asleepSeconds == 30 && ms[3].link == .asleep)
        // Nothing is closed twice.
        recorder.catchUp(to: t0.addingTimeInterval(240))
        #expect(recorder.history.minutes.count == 4)
    }

    @Test("唤醒后 30 秒内的重新连接算作睡眠，不算断开")
    func reconnectAfterWake() {
        let store = NetworkObservationStore(mode: .simulation)
        let checker = NetworkQualityChecker(store: store, prober: SimulatedQualityProber(), isSimulated: true)
        let recorder = NetworkHistoryRecorder(store: store, quality: checker)
        var sim = SimulatedNetwork(place: .homeWiFi, seed: 2)
        for r in sim.refresh() { store.ingest(r, delivery: .read, at: t0) }
        for s in sim.perform(.sleep) { store.ingest(s.reading, at: t0.addingTimeInterval(10 + s.delay)) }
        for s in sim.perform(.wake) { store.ingest(s.reading, at: t0.addingTimeInterval(120 + s.delay)) }
        for r in sim.refresh() { store.ingest(r, delivery: .read, at: t0.addingTimeInterval(130)) }
        recorder.catchUp(to: t0.addingTimeInterval(240))
        #expect(recorder.history.last?.link == .wifi)
        #expect(recorder.history.minutes.allSatisfy { $0.offlineSeconds == 0 })
        #expect(NetworkEpisodes.find(in: recorder.history.minutes).filter { $0.kind == .offline }.isEmpty)
    }

    @Test("结论：未连接、无应答、变慢、路由器慢、信号弱、良好，按顺序取第一个")
    func verdict() {
        let store = NetworkObservationStore(mode: .simulation)
        var sim = SimulatedNetwork(place: .homeWiFi, seed: 2)
        for r in sim.refresh() { store.ingest(r, delivery: .read, at: t0) }
        let s = store.snapshot
        // Three rounds of each outcome: the minimum before a lane is graded.
        func q(internet: [QualityOutcome], router: [QualityOutcome] = [.answered(ms: 3)]) -> NetworkQualitySummary {
            var out = NetworkQualitySummary.off
            out.isOn = true
            out.internet = NetworkQualityChecker.reading(.internet, internet + internet + internet)
            out.router = NetworkQualityChecker.reading(.router, router + router + router)
            return out
        }
        let off = NetworkVerdict(s, quality: .off)
        #expect(off.title == L("Connected") && off.level == .neutral, "unmeasured is not green")
        var early = NetworkQualitySummary.off
        early.isOn = true
        early.internet = NetworkQualityChecker.reading(.internet, [.noAnswer, .noAnswer])
        #expect(early.internet == .measuring)
        #expect(NetworkVerdict(s, quality: early).level == .neutral, "two unanswered rounds are not 'internet not answering'")
        #expect(NetworkVerdict(s, quality: q(internet: [.answered(ms: 20)])).title == L("Network is good"))
        #expect(NetworkVerdict(s, quality: q(internet: [.answered(ms: 100)])).level == .attention)
        #expect(NetworkVerdict(s, quality: q(internet: [.answered(ms: 400)])).title == L("Internet is slow"))
        #expect(NetworkVerdict(s, quality: q(internet: [.noAnswer, .noAnswer])).title == L("Internet not answering"))
        #expect(NetworkVerdict(s, quality: q(internet: [.answered(ms: 20)], router: [.answered(ms: 90)])).title == L("Router responds slowly"))
        for x in sim.perform(.weakenSignal) { store.ingest(x.reading, at: t0.addingTimeInterval(10 + x.delay)) }
        for r in sim.refresh() { store.ingest(r, delivery: .read, at: t0.addingTimeInterval(11)) }
        #expect(NetworkVerdict(store.snapshot, quality: q(internet: [.answered(ms: 20)])).title == L("Wi-Fi signal is weak"))
        for x in sim.perform(.disconnect) { store.ingest(x.reading, at: t0.addingTimeInterval(20 + x.delay)) }
        #expect(NetworkVerdict(store.snapshot, quality: q(internet: [.answered(ms: 20)])).level == .neutral)
    }

    @Test("相对日期：今天、昨天、其他日子")
    func dayTime() {
        let now = Date()
        #expect(NXFormat.dayTime(now, now: now).hasPrefix(L("Today %@", "").trimmingCharacters(in: .whitespaces)))
        #expect(NXFormat.dayTime(now.addingTimeInterval(-86_400), now: now).hasPrefix(L("Yesterday %@", "").trimmingCharacters(in: .whitespaces)))
    }
}
