import Foundation
import Testing
@testable import NexusCore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000) // a whole minute

/// A live source that delivers nothing by itself; the tests ingest readings directly.
private final class QuietSource: NetworkObservationSource, @unchecked Sendable {
    let mode = AppMode.live
    let meter = ObservationCostMeter()
    func start(_ sink: NetworkReadingSink) {}
    func refresh() {}
    func stop() {}
}

private func minute(_ start: Date, link: NetworkSeries.LinkState = .wifi, offline: Double = 0, internet: Double? = 18, answered: Int = 6) -> NetworkMinute {
    var m = NetworkMinute(start: start, link: offline >= 60 ? .offline : link)
    m.offlineSeconds = offline
    if offline < 60, let internet { m.internet = .init(checks: 6, answered: answered, median: answered > 0 ? internet : nil) }
    return m
}

@Suite("网络模块：本机存储")
struct NetworkArchiveTests {
    @Test("分钟记录的存储形式：短键、省略默认值、不到 120 字节，往返只保留到十分位")
    func minuteCoding() throws {
        var m = NetworkMinute(start: t0, link: .wifi)
        m.internet = .init(checks: 6, answered: 6, median: 17.234)
        m.router = .init(checks: 6, answered: 5, median: 2.04)
        m.rssi = -53.27
        m.received = 184_000.4
        m.sent = 21_000
        let data = try JSONEncoder().encode(m)
        #expect(data.count < 120)
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.contains("viaTunnel") && !text.contains("\"o\"") && !text.contains("\"v\""))
        let back = try JSONDecoder().decode(NetworkMinute.self, from: data)
        #expect(back.start == t0 && back.link == .wifi && back.metered == false)
        #expect(back.internet == .init(checks: 6, answered: 6, median: 17.2))
        #expect(back.rssi == -53.3 && back.received == 184_000 && back.sent == 21_000)
        // Counts that cannot be true are refused rather than shown.
        #expect(throws: (any Error).self) { _ = try JSONDecoder().decode(NetworkMinute.self, from: Data(#"{"t":1800000000,"i":[2,3]}"#.utf8)) }
    }

    @Test("按 UTC 日分文件追加；损坏的行跳过，重复的分钟只留一条，过期文件删除，文件仅本人可读")
    func archive() throws {
        let folder = makeTempDirectory().appendingPathComponent("network-history")
        let archive = NetworkHistoryArchive(folder: folder)
        let midnight = Date(timeIntervalSince1970: 1_800_057_600) // 00:00 UTC
        let starts = (-2...1).map { midnight.addingTimeInterval(Double($0) * 60) }
        for s in starts { archive.append(minute(s)) }
        #expect(archive.hasPending)
        archive.flush()
        #expect(!archive.hasPending)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).map(\.lastPathComponent).sorted()
        #expect(files == [NetworkHistoryArchive.dayName(starts[0]) + ".jsonl", NetworkHistoryArchive.dayName(midnight) + ".jsonl"])
        #expect(posixPermissions(folder.appendingPathComponent(files[1])) == 0o600)
        #expect(posixPermissions(folder) == 0o700)

        // A torn line and a minute written twice (around a crash).
        let today = folder.appendingPathComponent(files[1])
        let handle = try FileHandle(forWritingTo: today)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"t":180005"#.utf8) + Data("\n".utf8) + JSONEncoder().encode(minute(midnight)) + Data("\n".utf8))
        try handle.close()
        let loaded = archive.load(now: midnight.addingTimeInterval(3_600))
        #expect(loaded.map(\.start) == starts)

        // Files older than the retention are deleted when loading.
        let old = folder.appendingPathComponent(NetworkHistoryArchive.dayName(midnight.addingTimeInterval(-10 * 86_400)) + ".jsonl")
        try JSONEncoder().encode(minute(midnight.addingTimeInterval(-10 * 86_400))).write(to: old)
        #expect(archive.load(now: midnight.addingTimeInterval(3_600)).count == 4)
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(archive.size() > 0)

        archive.erase()
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(archive.load(now: midnight).isEmpty)
    }
}

@Suite("网络模块：监视器")
@MainActor
struct NetworkMonitorTests {
    @Test("真实模式：每分钟记录写入本机，重启后历史还在；清除后文件消失")
    func persistence() {
        let folder = makeTempDirectory().appendingPathComponent("network-history")
        let clock = ManualClock(t0)
        func make() -> NetworkMonitor {
            NetworkMonitor(mode: .live, folder: folder, clock: clock, settings: { AppSettings() }, post: { _ in }, source: { QuietSource() })
        }
        let first = make()
        first.start()
        #expect(!first.quality.isOn, "real quality checks stay off by default")
        var sim = SimulatedNetwork(place: .homeWiFi, seed: 3)
        for i in 0..<37 {
            clock.set(t0.addingTimeInterval(Double(i) * 10))
            for r in sim.refresh() { first.store.ingest(r, delivery: .read, at: clock.now) }
        }
        first.recorder.catchUp(to: clock.now)
        let recorded = first.recorder.history.minutes
        #expect(recorded.count == 6)
        first.stop()
        #expect(first.storedBytes > 0)

        let second = make()
        second.start()
        #expect(second.recorder.history.minutes.map(\.start) == recorded.map(\.start))
        #expect(second.recorder.history.minutes.map(\.link) == recorded.map(\.link))
        second.clearHistory()
        #expect(second.recorder.history.minutes.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        second.stop()
    }

    @Test("模拟模式不写磁盘，检测是虚构的，有一周历史")
    func simulationWritesNothing() {
        let folder = makeTempDirectory().appendingPathComponent("network-history")
        let monitor = NetworkMonitor(mode: .simulation, folder: folder, settings: { AppSettings() }, post: { _ in })
        monitor.startSimulated(now: t0, running: false)
        monitor.replaySimulated([.disconnect], at: t0, for: 180)
        monitor.flush()
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(monitor.quality.isSimulated)
        #expect(monitor.range(7 * 86_400).period.awake > 4 * 86_400)
    }

    @Test("一句话结论在各处一致：菜单栏显示延迟、✕ 或 ✓")
    func glance() {
        let monitor = NetworkMonitor(mode: .simulation, folder: nil, settings: { AppSettings() }, post: { _ in })
        monitor.startSimulated(now: t0, running: false)
        monitor.replaySimulated([], at: t0, for: 120)
        let connected = monitor.glance(now: t0.addingTimeInterval(122))
        #expect(connected.overview.status == .connected)
        #expect(connected.latency != nil && connected.menuBarText.hasSuffix("ms"))
        monitor.quality.turnOff()
        #expect(monitor.glance(now: t0.addingTimeInterval(122)).menuBarText == "✓")
        monitor.replaySimulated([.disconnect], at: t0.addingTimeInterval(130), for: 60)
        let offline = monitor.glance(now: t0.addingTimeInterval(200))
        #expect(offline.menuBarText == "✕" && offline.verdict.title == L("Not connected"))
    }

    @Test("问题通知默认关闭；打开后断开满 2 分钟发一条")
    func notificationsFollowTheSetting() {
        for notify in [false, true] {
            var drafts: [EventDraft] = []
            var settings = AppSettings()
            settings.network.notifyProblems = notify
            let monitor = NetworkMonitor(mode: .simulation, folder: nil, settings: { settings }, post: { drafts.append($0) })
            monitor.startSimulated(now: t0, running: false)
            monitor.replaySimulated([.disconnect], at: t0, for: 240)
            if notify {
                #expect(drafts.count == 1)
                #expect(drafts.first?.category == .networkCheck && drafts.first?.title.key == "No connection")
            } else {
                #expect(drafts.isEmpty)
            }
        }
    }

    @Test("通知规则：断开和无应答满 2 分钟、变慢满 5 分钟各一次，持续期间不重复，恢复后可再次通知")
    func alertRules() {
        var alerts = NetworkAlerts()
        var history = NetworkHistory()
        var next = t0
        func add(_ count: Int, _ make: (Date) -> NetworkMinute) -> [String] {
            var keys: [String] = []
            for _ in 0..<count {
                history.append(make(next))
                next = next.addingTimeInterval(60)
                keys += alerts.check(history).map(\.kind.key)
            }
            return keys
        }
        #expect(add(10, { minute($0) }).isEmpty)
        #expect(add(1, { minute($0, offline: 60) }).isEmpty, "one minute is not worth a notification")
        #expect(add(3, { minute($0, offline: 60) }) == ["offline"], "once, at two minutes")
        #expect(add(3, { minute($0) }).isEmpty)
        #expect(add(2, { minute($0, answered: 0) }) == ["noInternet"])
        #expect(add(3, { minute($0) }).isEmpty)
        #expect(add(4, { minute($0, internet: 240) }).isEmpty, "four slow minutes: not yet")
        #expect(add(3, { minute($0, internet: 240) }) == ["slowInternet"])
        #expect(add(4, { minute($0) }).isEmpty)
        #expect(add(2, { minute($0, offline: 60) }) == ["offline"], "a new outage is notified again")
    }

    @Test("时钟被调回超过 5 分钟：丢弃“未来”的分钟，继续记录")
    func clockSetBack() {
        let store = NetworkObservationStore(mode: .simulation)
        let checker = NetworkQualityChecker(store: store, prober: SimulatedQualityProber(), isSimulated: true)
        let recorder = NetworkHistoryRecorder(store: store, quality: checker)
        var sim = SimulatedNetwork(place: .homeWiFi, seed: 2)
        for i in 0...60 { for r in sim.refresh() { store.ingest(r, delivery: .read, at: t0.addingTimeInterval(Double(i) * 10)) } }
        recorder.catchUp(to: t0.addingTimeInterval(600))
        #expect(recorder.history.minutes.count == 10)
        recorder.catchUp(to: t0.addingTimeInterval(120))
        #expect(recorder.history.minutes.count == 2)
        recorder.catchUp(to: t0.addingTimeInterval(300))
        #expect(recorder.history.minutes.count == 5)
    }

    @Test("低电量模式下质量检测放宽到每 30 秒")
    func relaxedCadence() {
        let store = NetworkObservationStore(mode: .simulation)
        let checker = NetworkQualityChecker(store: store, prober: SimulatedQualityProber(), isSimulated: true)
        #expect(checker.interval == 10)
        checker.relaxed = true
        #expect(checker.interval == 30)
    }
}

@Suite("网络模块：设置")
struct NetworkSettingsTests {
    @Test("默认全关；旧设置文件里的 networkScenario 被忽略；无法解析的目标不会被检测")
    func decoding() throws {
        let fresh = try JSONFileStore.decoder().decode(AppSettings.self, from: Data("{}".utf8))
        #expect(fresh.network == NetworkSettings())
        #expect(!fresh.network.qualityChecks && fresh.network.qualityTargets.isEmpty && !fresh.network.notifyProblems)
        let old = #"{"networkScenario":"allHealthy","network":{"qualityChecks":true,"targets":["1.1.1.1","bad host!","[2001:db8::1]:853"]}}"#
        let s = try JSONFileStore.decoder().decode(AppSettings.self, from: Data(old.utf8))
        #expect(s.network.qualityChecks)
        #expect(s.network.qualityTargets.map(\.display) == ["1.1.1.1:443", "[2001:db8::1]:853"])
        #expect(s.network.qualityTargets.map(\.inputText) == ["1.1.1.1", "[2001:db8::1]:853"])
        // A round trip keeps them.
        let again = try JSONFileStore.decoder().decode(AppSettings.self, from: JSONFileStore.encoder().encode(s))
        #expect(again.network == s.network)
    }
}

@Suite("网络模块：边界情况")
struct NetworkEdgeCaseTests {
    @Test("不回应 ICMP 的路由器不算“路由器响应慢”；部分丢失才算")
    func silentRouter() {
        func minutes(answered: Int) -> [NetworkMinute] {
            (0..<6).map { i in
                var m = minute(t0.addingTimeInterval(Double(i) * 60))
                m.router = .init(checks: 6, answered: answered, median: answered > 0 ? 2 : nil)
                return m
            }
        }
        #expect(NetworkEpisodes.find(in: minutes(answered: 0)).isEmpty)
        #expect(NetworkEpisodes.find(in: minutes(answered: 3)).contains { if case .slowRouter = $0.kind { true } else { false } })
    }
}

@Suite("网络模块：开销")
struct NetworkCostTests {
    @Test("八天完整历史：约 1 MB，读入不到一秒")
    func eightDays() throws {
        let folder = makeTempDirectory().appendingPathComponent("network-history")
        let archive = NetworkHistoryArchive(folder: folder)
        let end = t0
        let minutes = SimulatedNetworkWeek.minutes(from: end.addingTimeInterval(-8 * 86_400), to: end)
        for m in minutes { archive.append(m) }
        archive.flush()
        let size = archive.size()
        let start = Date()
        let loaded = archive.load(now: end)
        let seconds = Date().timeIntervalSince(start)
        #expect(loaded.count == minutes.count)
        #expect(size < 2_000_000, "\(size) bytes")
        #expect(seconds < 1, "\(seconds) s")
        print("8 days: \(minutes.count) minutes, \(size) bytes, loaded in \(Int(seconds * 1000)) ms")
        archive.prune(now: end.addingTimeInterval(3 * 86_400))
        #expect(archive.load(now: end.addingTimeInterval(3 * 86_400)).count < minutes.count)
    }
}

extension NetworkEdgeCaseTests {
    @Test("换网络时的短暂断开（不到 10 秒）不算断开")
    func briefDropIsNotAnOutage() {
        var ms = (0..<4).map { minute(t0.addingTimeInterval(Double($0) * 60)) }
        ms[1].offlineSeconds = 2
        #expect(NetworkEpisodes.find(in: ms).isEmpty)
        ms[2].offlineSeconds = 9
        #expect(NetworkEpisodes.find(in: ms).map(\.kind) == [.offline], "merged with the next minute: 11 s")
        #expect(NetworkPeriod(ms, episodes: NetworkEpisodes.find(in: ms)).outages == 1)
    }
}
