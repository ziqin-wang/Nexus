import Foundation
import Testing
@testable import NexusCore

// Phase 2B: quality checks. Fictional networks and scripted results only; the live prober is
// exercised with its gate closed, which sends nothing.

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

/// Returns scripted results and records every plan it was asked to send.
private final class ScriptedProber: NetworkQualityProber, @unchecked Sendable {
    let plans = LockedValue<[QualityPlan]>([])
    let allowed = LockedValue(false)
    var router: QualityOutcome? = .answered(ms: 3)
    var targets: [QualityOutcome] = [.answered(ms: 20), .answered(ms: 30)]
    var during: (@Sendable () async -> Void)?

    func allow(_ allowed: Bool) { self.allowed.set(allowed) }

    func measure(_ plan: QualityPlan) async -> QualityPlan.Result {
        plans.withLock { $0.append(plan) }
        await during?()
        return QualityPlan.Result(router: plan.router == nil ? nil : router, targets: Array(targets.prefix(plan.targets.count)))
    }
}

@MainActor
private struct Harness {
    let clock = ManualClock(t0)
    let store: NetworkObservationStore
    var sim: SimulatedNetwork
    let prober = ScriptedProber()
    let checker: NetworkQualityChecker

    init(_ place: SimulatedNetwork.Place = .homeWiFi) {
        store = NetworkObservationStore(mode: .simulation, clock: clock)
        sim = SimulatedNetwork(place: place, seed: 3)
        checker = NetworkQualityChecker(store: store, prober: prober, isSimulated: false, clock: clock)
        for r in sim.refresh() { store.ingest(r, delivery: .read, at: t0) }
    }

    mutating func perform(_ action: SimulatedNetwork.Action) {
        for s in sim.perform(action) { store.ingest(s.reading, at: clock.now.addingTimeInterval(s.delay)) }
        for r in sim.refresh() { store.ingest(r, delivery: .read, at: clock.now.addingTimeInterval(1)) }
    }

    func rounds(_ n: Int) async {
        for _ in 0..<n {
            await checker.runRound()
            clock.advance(by: 10)
        }
    }
}

@Suite("网络质量：目标、统计与评级")
struct NetworkQualityModelTests {
    @Test("参照目标解析：默认 443、主机:端口、IPv6、去重与数量上限")
    func targets() throws {
        #expect(try QualityTarget.parse("1.1.1.1") == QualityTarget(host: "1.1.1.1", port: 443))
        #expect(try QualityTarget.parse(" example.test:8443 ") == QualityTarget(host: "example.test", port: 8443))
        #expect(try QualityTarget.parse("[2001:db8::1]:853") == QualityTarget(host: "2001:db8::1", port: 853))
        #expect(try QualityTarget.parse("2001:db8::1").port == 443)
        #expect(try QualityTarget.parse("2001:db8::1").display == "[2001:db8::1]:443")
        #expect(throws: (any Error).self) { try QualityTarget.parse("example.test:0") }
        #expect(throws: (any Error).self) { try QualityTarget.parse("bad host") }
        #expect(try QualityTarget.parseList("1.1.1.1, 8.8.8.8，1.1.1.1").count == 2)
        #expect(throws: (any Error).self) { try QualityTarget.parseList("  ") }
        #expect(throws: (any Error).self) { try QualityTarget.parseList("a.test b.test c.test d.test") }
        #expect(QualityTarget(host: "1.1.1.1").isAddress && !QualityTarget(host: "example.test").isAddress)
    }

    @Test("一轮的互联网结果取最快的参照；全部无应答才算未应答")
    func internetOfRound() {
        func round(_ t: [QualityOutcome]) -> QualityRound { QualityRound(at: t0, epoch: 0, router: nil, targets: t) }
        #expect(round([.answered(ms: 40), .answered(ms: 25)]).internet == .answered(ms: 25))
        #expect(round([.noAnswer, .answered(ms: 60)]).internet == .answered(ms: 60))
        #expect(round([.noAnswer, .failed]).internet == .noAnswer)
        #expect(round([.failed]).internet == .failed)
        #expect(round([]).internet == nil)
    }

    @Test("统计：中位数、95 分位、抖动与未应答比例")
    func stats() {
        let s = QualityStats([.answered(ms: 10), .answered(ms: 14), .noAnswer, .answered(ms: 12), .answered(ms: 30)])
        #expect(s.attempts == 5 && s.answered == 4)
        #expect(s.median == 13)
        #expect(abs((s.p95 ?? 0) - 27.6) < 0.001)
        let jitter: Double = (4 + 2 + 18) / 3
        #expect(s.jitter == jitter)
        #expect(s.unansweredShare == 0.2)
        let none = QualityStats([.noAnswer, .failed])
        #expect(none.median == nil && none.jitter == nil && none.unansweredShare == 1)
    }

    @Test("固定评级：路由器与互联网各自的延迟界线，未应答取较差者")
    func grades() {
        func stats(_ ms: Double, misses: Int = 0) -> QualityStats {
            QualityStats(Array(repeating: QualityOutcome.answered(ms: ms), count: 20 - misses) + Array(repeating: .noAnswer, count: misses))
        }
        #expect(QualityGrade(.router, stats(20)) == .good)
        #expect(QualityGrade(.router, stats(21)) == .fair)
        #expect(QualityGrade(.router, stats(61)) == .degraded)
        #expect(QualityGrade(.internet, stats(60)) == .good)
        #expect(QualityGrade(.internet, stats(150)) == .fair)
        #expect(QualityGrade(.internet, stats(151)) == .degraded)
        // 1 of 20 unanswered is 5 %: fair; 4 of 20 is 20 %: degraded, however fast.
        #expect(QualityGrade(.internet, stats(10, misses: 1)) == .fair)
        #expect(QualityGrade(.internet, stats(10, misses: 4)) == .degraded)
        #expect(QualityGrade(.internet, QualityStats([.noAnswer])) == .degraded)
    }

    @Test("流量估算")
    func traffic() {
        var sent = QualitySent()
        sent.echoes = 10
        sent.handshakes = 20
        let expected: Double = 900 + 6_800
        let hourly: Double = 360 * 770
        #expect(sent.checks == 30 && sent.estimatedBytes == expected)
        #expect(QualitySent.hourlyBytes(targets: 2, interval: 10) == hourly)
        #expect(NXFormat.share(0) == "0%" && NXFormat.share(0.004) == "<1%" && NXFormat.share(0.125) == "13%")
    }
}

@Suite("网络质量：检测时机与结果归属")
@MainActor
struct NetworkQualityCheckerTests {
    @Test("关闭时不发送；开启后才发送，关闭后立刻停止")
    func offSendsNothing() async {
        let h = Harness()
        await h.rounds(3)
        #expect(h.prober.plans.value.isEmpty && h.checker.sent.checks == 0)
        #expect(!h.prober.allowed.value)
        #expect(h.checker.summary(now: h.clock.now) == NetworkQualitySummary(isOn: false, router: .off, internet: .off, targets: [], interval: 10, window: 300, viaTunnel: false))

        h.checker.turnOn(QualityTarget.suggested, running: false)
        #expect(h.prober.allowed.value)
        await h.rounds(2)
        #expect(h.prober.plans.value.count == 2)
        #expect(h.checker.sent.echoes == 2 && h.checker.sent.handshakes == 4)

        h.checker.turnOff()
        #expect(!h.prober.allowed.value)
        await h.rounds(2)
        #expect(h.prober.plans.value.count == 2)
    }

    @Test("只检测确认的参照目标和本网络的 IPv4 路由器")
    func contactsOnlyConfirmedTargets() async throws {
        let h = Harness()
        let targets = [try QualityTarget.parse("192.0.2.10"), try QualityTarget.parse("198.51.100.7:8443")]
        h.checker.turnOn(targets, running: false)
        await h.rounds(1)
        let plan = try #require(h.prober.plans.value.first)
        #expect(plan.targets == targets)
        #expect(plan.router == h.store.snapshot.configuration.value.value?.routerV4)
        #expect(plan.router?.family == .v4)
    }

    @Test("断开、睡眠时不发送；网络变化后先等一轮再测")
    func pausesAndSettles() async {
        var h = Harness()
        h.checker.turnOn(QualityTarget.suggested, running: false)
        await h.rounds(1)
        #expect(h.prober.plans.value.count == 1)

        h.perform(.disconnect)
        await h.rounds(3)
        #expect(h.prober.plans.value.count == 1)
        #expect(h.checker.summary(now: h.clock.now).internet == .paused(.notConnected))

        h.perform(.join(.officeEthernet))
        await h.rounds(1)
        #expect(h.prober.plans.value.count == 1, "the first round on a new network is skipped")
        #expect(h.checker.summary(now: h.clock.now).internet == .measuring)
        await h.rounds(1)
        #expect(h.prober.plans.value.count == 2)

        h.perform(.sleep)
        await h.rounds(2)
        #expect(h.prober.plans.value.count == 2)
        #expect(h.checker.summary(now: h.clock.now).router == .paused(.asleep))
    }

    @Test("测量期间网络变了：结果丢弃，但发送次数照实记录")
    func staleResultsAreDiscarded() async {
        let h = Harness()
        let store = h.store
        let start = h.sim
        h.prober.during = {
            await MainActor.run {
                var sim = start
                for s in sim.perform(.join(.phoneHotspot)) { store.ingest(s.reading, at: t0.addingTimeInterval(5 + s.delay)) }
                for r in sim.refresh() { store.ingest(r, delivery: .read, at: t0.addingTimeInterval(6)) }
            }
        }
        h.checker.turnOn(QualityTarget.suggested, running: false)
        await h.rounds(1)
        #expect(h.prober.plans.value.count == 1)
        #expect(h.checker.rounds.isEmpty)
        #expect(h.checker.sent.checks == 3)
    }

    @Test("默认路由经隧道时不检测路由器，互联网结果注明经隧道")
    func tunnel() async {
        var h = Harness()
        h.perform(.tunnel(true))
        h.checker.turnOn(QualityTarget.suggested, running: false)
        await h.rounds(3)
        #expect(h.prober.plans.value.allSatisfy { $0.router == nil })
        let q = h.checker.summary(now: h.clock.now)
        #expect(q.router == .paused(.routerBehindTunnel))
        #expect(q.viaTunnel)
        #expect(q.internet.stats?.median == 20)
    }

    @Test("经隧道时握手快于 3 毫秒：是本机隧道软件代答，不评级也不记入历史")
    func answeredOnThisMac() async {
        var h = Harness()
        h.perform(.tunnel(true))
        h.prober.targets = [.answered(ms: 0.6), .answered(ms: 0.8)]
        h.checker.turnOn(QualityTarget.suggested, running: false)
        await h.rounds(4)
        let q = h.checker.summary(now: h.clock.now)
        #expect(q.internet == .paused(.answeredOnThisMac))
        #expect(NetworkVerdict(h.store.snapshot, quality: q).level == .neutral)
        let recorder = NetworkHistoryRecorder(store: h.store, quality: h.checker)
        recorder.catchUp(to: h.clock.now.addingTimeInterval(120))
        #expect(!recorder.history.minutes.isEmpty && recorder.history.minutes.allSatisfy { $0.internet == nil })
        // Without a tunnel, a fast answer is just a fast network.
        h.perform(.tunnel(false))
        await h.rounds(5)
        #expect(h.checker.summary(now: h.clock.now).internet.grade == .good)
    }

    @Test("从不回应回显的路由器显示为不回应，不算丢包，也不画进图表")
    func silentRouter() async {
        let h = Harness()
        h.prober.router = .noAnswer
        h.checker.turnOn(QualityTarget.suggested, running: false)
        await h.rounds(3)
        let q = h.checker.summary(now: h.clock.now)
        #expect(q.router == .silent)
        #expect(q.internet.grade == .good)
        let domain = t0...h.clock.now
        #expect(h.checker.points(.router, in: domain).misses.isEmpty)
        #expect(h.checker.points(.internet, in: domain).answers.count == 3)
    }

    @Test("统计只用当前网络近 5 分钟的结果；按流量计费时间隔放宽到 30 秒")
    func windowAndMetered() async {
        var h = Harness()
        h.checker.turnOn(QualityTarget.suggested, running: false)
        h.prober.targets = [.answered(ms: 200)]
        await h.rounds(10)
        h.prober.targets = [.answered(ms: 20)]
        h.clock.advance(by: 300)
        await h.rounds(3)
        #expect(h.checker.summary(now: h.clock.now).internet.stats?.attempts == 3)
        #expect(h.checker.summary(now: h.clock.now).targets.map(\.stats.answered) == [3, 0])
        #expect(h.checker.interval == 10)

        h.perform(.join(.phoneHotspot))
        #expect(h.checker.interval == 30)
        #expect(h.checker.summary(now: h.clock.now).internet == .measuring)
    }

    @Test("模拟历史回放：按模拟网络生成，信号变弱时路由器变慢")
    func simulatedReplay() {
        let store = NetworkObservationStore(mode: .simulation)
        let checker = NetworkQualityChecker.simulated(store: store)
        var sim = SimulatedNetwork(place: .homeWiFi, seed: 5)
        for r in sim.refresh() { store.ingest(r, delivery: .read, at: t0) }
        checker.turnOn(QualityTarget.suggested, running: false)
        for i in 0..<30 { checker.replayRound(at: t0.addingTimeInterval(Double(i) * 10)) }
        let strong = checker.summary(now: t0.addingTimeInterval(290)).router.stats?.median ?? 0
        for s in sim.perform(.weakenSignal) { store.ingest(s.reading, at: t0.addingTimeInterval(300 + s.delay)) }
        for r in sim.refresh() { store.ingest(r, delivery: .read, at: t0.addingTimeInterval(301)) }
        for i in 31..<61 { checker.replayRound(at: t0.addingTimeInterval(Double(i) * 10)) }
        let weak = checker.summary(now: t0.addingTimeInterval(600)).router.stats?.median ?? 0
        #expect(checker.rounds.count >= 59)
        #expect(strong > 0 && weak > strong * 3)
    }

    @Test("真实检测器在闸门关闭时不发送任何数据")
    func liveGateClosed() async throws {
        let prober = LiveQualityProber()
        let store = NetworkObservationStore(mode: .simulation)
        let plan = QualityPlan(router: NetworkAddress("192.0.2.1"), targets: [QualityTarget(host: "192.0.2.2")], epoch: 0, at: t0, snapshot: store.snapshot)
        let result = await prober.measure(plan)
        #expect(result.router == .failed && result.targets == [.failed])
        #expect(prober.gate.attemptCount(.networkProbes) == 1, "one refusal covers the whole round")
        #expect(prober.gate.mode == .simulation)
        let live = NetworkQualityChecker.live(store: store)
        #expect(!live.isOn && !live.isSimulated)
    }
}

@Suite("网络质量：呈现")
@MainActor
struct NetworkQualityPresentationTests {
    @Test("链路上的路由器和互联网显示测得的延迟；关闭时注明未开启")
    func chain() async {
        let h = Harness()
        let off = NetworkStage.chain(h.store.snapshot, quality: h.checker.summary(now: h.clock.now), redactor: NetworkRedactor())
        let internetOff = off.first { $0.id == .internet }
        #expect(internetOff?.value == L("Not checked") && internetOff?.caption == L("Quality checks are off"))

        h.checker.turnOn(QualityTarget.suggested, running: false)
        await h.rounds(3)
        let on = NetworkStage.chain(h.store.snapshot, quality: h.checker.summary(now: h.clock.now), redactor: NetworkRedactor())
        #expect(on.first { $0.id == .router }?.value == "3 ms")
        #expect(on.first { $0.id == .internet }?.value == "20 ms")
        #expect(on.first { $0.id == .internet }?.condition == .normal)
        let facts = NetworkFact.facts(for: .internet, in: h.store.snapshot, quality: h.checker.summary(now: h.clock.now), redactor: NetworkRedactor())
        #expect(facts.contains { $0.label == "1.1.1.1:443" && $0.value.contains("3/3") })
    }

    @Test("验收摘要只报告检测次数和估算流量，不含延迟数值和目标地址")
    func summary() async {
        let h = Harness()
        h.checker.turnOn([QualityTarget(host: "192.0.2.10")], running: false)
        await h.rounds(4)
        let text = NetworkAcceptanceSummary.text(for: h.store, quality: h.checker.sent, now: h.clock.now)
        let bytes: Double = 4 * 90 + 4 * 340
        let expected = L("Quality checks: %@ router echoes and %@ TCP handshakes, about %@ (estimated)", "4", "4", NXFormat.dataAmount(bytes))
        #expect(text.contains(expected))
        #expect(!text.contains("192.0.2"))
        #expect(NetworkAcceptanceSummary.text(for: h.store, now: h.clock.now).contains(L("Quality checks: none sent")))
    }

    @Test("源码检查：只有 QualityProbes 含发包接口，且只由带开关的 LiveQualityProber 调用")
    func sendsOnlyThroughQualityProbes() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let dir = root.appendingPathComponent("Sources/NexusCore/NetworkQuality")
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
        #expect(files.count >= 3)
        let forbidden = [#"URLSession"#, #"NWConnection"#, #"NWListener"#, #"NWBrowser"#, #"CFSocket"#, #"CFStream"#, #"\bsocket\("#,
                         #"\bsendto\("#, #"\bsendmsg\("#, #"\bconnect\("#, #"getaddrinfo"#, #"gethostbyname"#, #"DNSService"#,
                         #"\bProcess\("#, #"NSTask"#, #"AppContainer"#, #"ICMPEcho"#]
        var callers: [String] = []
        for file in files where file.lastPathComponent != "QualityProbes.swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            for pattern in forbidden {
                #expect(text.range(of: pattern, options: .regularExpression) == nil, "\(file.lastPathComponent) uses \(pattern)")
            }
            if text.contains("QualityProbes.") { callers.append(file.lastPathComponent) }
        }
        #expect(callers == ["NetworkQualityChecker.swift"])
        // The two sends allowed: TCP handshake and ICMP echo. No HTTP, no name lookups of their own.
        let probes = try String(contentsOf: dir.appendingPathComponent("QualityProbes.swift"), encoding: .utf8)
        for pattern in [#"URLSession"#, #"getaddrinfo"#, #"\.send\("#, #"NWListener"#, #"\bProcess\("#] {
            #expect(probes.range(of: pattern, options: .regularExpression) == nil, "QualityProbes uses \(pattern)")
        }
    }

    @Test("ICMP 回显报文：校验和正确，只认自己的序号")
    func icmpPacket() {
        let p = ICMPEcho.packet(identifier: 0x1234, sequence: 7, v6: false)
        #expect(p[0] == 8)
        #expect(ICMPEcho.checksum(p) == 0, "a correct checksum sums to zero")
        var reply = [UInt8](repeating: 0, count: 20) + p
        reply[0] = 0x45
        reply[20] = 0
        #expect(ICMPEcho.isReply(reply, sequence: 7, v6: false))
        #expect(!ICMPEcho.isReply(reply, sequence: 8, v6: false))
        #expect(ICMPEcho.packet(identifier: 1, sequence: 1, v6: true)[0] == 128)
    }
}
