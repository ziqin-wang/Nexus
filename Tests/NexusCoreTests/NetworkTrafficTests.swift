import Darwin
import Foundation
import Testing
@testable import NexusCore

// Phase 2A checks before the first real read: what the traffic figures mean, units, the
// acceptance summary and NEXUS's own network use. Fictional input only.

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

@MainActor
private func replay(_ sim: inout SimulatedNetwork, into store: NetworkObservationStore, at date: Date, after seconds: TimeInterval = 5) {
    for r in sim.refresh(after: seconds) { store.ingest(r, delivery: .read, at: date) }
}

@MainActor
private func perform(_ action: SimulatedNetwork.Action, _ sim: inout SimulatedNetwork, into store: NetworkObservationStore, at date: Date) {
    for s in sim.perform(action) { store.ingest(s.reading, at: date.addingTimeInterval(s.delay)) }
}

@Suite("网络观测：流量口径")
@MainActor
struct NetworkTrafficMeaningTests {
    @Test("隧道开启时：当前连接只算物理接口一次，隧道单列，所有接口合计会重复计算")
    func tunnelIsNotDoubleCounted() {
        let old = [InterfaceCounter(name: "en0", received: 10_000, sent: 5_000), InterfaceCounter(name: "utun5", received: 1_000, sent: 500),
                   InterfaceCounter(name: "awdl0", received: 100, sent: 100), InterfaceCounter(name: "bridge0", received: 0, sent: 0)]
        let new = [InterfaceCounter(name: "en0", received: 12_120, sent: 6_060), InterfaceCounter(name: "utun5", received: 3_000, sent: 1_500),
                   InterfaceCounter(name: "awdl0", received: 120, sent: 110), InterfaceCounter(name: "bridge0", received: 0, sent: 0)]
        let t = NetworkTraffic.between(old, new, seconds: 2, link: "en0")!
        #expect(t.linkBytes == ByteCount(received: 2_120, sent: 1_060))
        #expect(t.tunnelBytes == ByteCount(received: 2_000, sent: 1_000))
        #expect(t.allBytes == ByteCount(received: 4_140, sent: 2_070))
        #expect(t.link == ThroughputSample(bytesInPerSecond: 1_060, bytesOutPerSecond: 530))
        // The tunnelled 2 000 bytes appear in both the tunnel and the link: the sum is not traffic.
        #expect(t.allBytes.received > t.linkBytes!.received + 1_000)
    }

    @Test("新出现或计数回退的接口不计入该区间")
    func newOrResetInterfacesAreSkipped() {
        let old = [InterfaceCounter(name: "en0", received: 5_000, sent: 5_000)]
        let new = [InterfaceCounter(name: "en0", received: 4_000, sent: 6_000), InterfaceCounter(name: "utun7", received: 9_000, sent: 9_000)]
        let t = NetworkTraffic.between(old, new, seconds: 1, link: "en0")!
        #expect(t.linkBytes == nil)
        #expect(t.tunnelBytes == nil)
        #expect(t.allBytes == ByteCount())
        #expect(NetworkTraffic.between(old, old, seconds: 0, link: "en0") == nil)
    }

    @Test("模拟隧道：默认路由在隧道上时，当前连接仍是物理接口")
    func simulatedTunnel() {
        var sim = SimulatedNetwork(place: .homeWiFi)
        let store = NetworkObservationStore(mode: .simulation)
        replay(&sim, into: store, at: t0)
        perform(.tunnel(true), &sim, into: store, at: t0.addingTimeInterval(1))
        replay(&sim, into: store, at: t0.addingTimeInterval(5))
        replay(&sim, into: store, at: t0.addingTimeInterval(10))
        let s = store.snapshot
        #expect(s.primaryInterface?.name == "utun5")
        #expect(s.physicalLink?.name == "en0")
        let t = s.traffic.value.value!
        #expect(t.linkName == "en0")
        let link = t.linkBytes!, tunnels = t.tunnelBytes!
        #expect(link.received > tunnels.received)
        #expect(t.allBytes.received >= link.received + tunnels.received)
    }

    @Test("断开后：没有当前连接流量，图表不画点，只有所有接口合计")
    func disconnectedHasNoLinkTraffic() {
        var sim = SimulatedNetwork(place: .homeWiFi)
        let store = NetworkObservationStore(mode: .simulation)
        replay(&sim, into: store, at: t0)
        replay(&sim, into: store, at: t0.addingTimeInterval(5))
        #expect(store.snapshot.traffic.value.value?.link != nil)
        let points = store.series.linkDownload.count
        perform(.disconnect, &sim, into: store, at: t0.addingTimeInterval(6))
        for i in 2...6 { replay(&sim, into: store, at: t0.addingTimeInterval(Double(i) * 5)) }
        let t = store.snapshot.traffic.value.value!
        #expect(t.link == nil && t.linkName == nil)
        #expect(store.series.linkDownload.count == points)
        #expect(store.transferred.linkSeconds == 5)
        #expect(store.transferred.measuredSeconds == 30)
        #expect(store.snapshot.physicalLink == nil)
        #expect(NetworkFact.trafficFacts(store.snapshot).first?.value == L("Not connected"))
    }

    @Test("睡眠前后的计数不相减")
    func noRateAcrossSleep() {
        var sim = SimulatedNetwork(place: .homeWiFi)
        let store = NetworkObservationStore(mode: .simulation)
        replay(&sim, into: store, at: t0)
        perform(.sleep, &sim, into: store, at: t0.addingTimeInterval(1))
        perform(.wake, &sim, into: store, at: t0.addingTimeInterval(3_600))
        replay(&sim, into: store, at: t0.addingTimeInterval(3_605))
        #expect(store.snapshot.traffic.value == .unavailable(.awaitingSample))
        replay(&sim, into: store, at: t0.addingTimeInterval(3_610))
        #expect(store.snapshot.traffic.value.value?.link != nil)
        #expect(store.transferred.measuredSeconds == 5)
        #expect(store.transferred.linkSeconds == 5)
    }

    @Test("接口计数解析：取名称和 64 位计数，跳过回环和地址消息")
    func parseInterfaceCounters() {
        func ifinfo(_ name: String, flags: Int32 = 0, received: UInt64, sent: UInt64) -> [UInt8] {
            var sdl = [UInt8](repeating: 0, count: 20)
            sdl[0] = 20
            sdl[1] = UInt8(AF_LINK)
            sdl[5] = UInt8(name.utf8.count)
            for (i, b) in name.utf8.enumerated() { sdl[8 + i] = b }
            var m = if_msghdr2()
            m.ifm_msglen = UInt16(MemoryLayout<if_msghdr2>.size + sdl.count)
            m.ifm_version = UInt8(RTM_VERSION)
            m.ifm_type = UInt8(RTM_IFINFO2)
            m.ifm_flags = flags
            m.ifm_data.ifi_ibytes = received
            m.ifm_data.ifi_obytes = sent
            return withUnsafeBytes(of: m) { Array($0) } + sdl
        }
        var address = [UInt8](repeating: 0, count: 24)
        address[0] = 24
        address[3] = UInt8(RTM_NEWMADDR2)
        let buffer = ifinfo("lo0", flags: IFF_LOOPBACK, received: 1, sent: 1) + ifinfo("en0", received: 5_000_000_000, sent: 7) + address
            + ifinfo("utun3", received: 42, sent: 43)
        let counters = SystemNetworkParsing.interfaceCounters(buffer)
        #expect(counters == [InterfaceCounter(name: "en0", received: 5_000_000_000, sent: 7), InterfaceCounter(name: "utun3", received: 42, sent: 43)])
        #expect(SystemNetworkParsing.interfaceCounters(Array(buffer.prefix(10))).isEmpty)
    }

    @Test("睡眠区间：晚于显示范围的睡眠不会产生倒置区间（合盖崩溃的回归测试）")
    func sleepSpansNeverInvert() {
        func change(_ id: Int, _ seconds: TimeInterval, _ kind: NetworkChange.Kind) -> NetworkChange {
            NetworkChange(id: id, at: t0.addingTimeInterval(seconds), kind: kind, source: .power)
        }
        let domain = t0...t0.addingTimeInterval(600)
        // The screen's clock lags: the sleep is recorded 3 s after the end of the drawn range.
        #expect(NetworkChange.sleepSpans([change(0, 603, .sleep)], in: domain).isEmpty)
        #expect(NetworkChange.sleepSpans([change(0, 500, .sleep)], in: domain) == [t0.addingTimeInterval(500)...t0.addingTimeInterval(600)])
        #expect(NetworkChange.sleepSpans([change(0, -100, .sleep), change(1, 50, .wake)], in: domain) == [t0...t0.addingTimeInterval(50)])
        #expect(NetworkChange.sleepSpans([change(0, 100, .sleep), change(1, 100, .wake)], in: domain).isEmpty)
        #expect(NetworkChange.sleepSpans([change(0, 590, .sleep), change(1, 700, .wake)], in: domain) == [t0.addingTimeInterval(590)...t0.addingTimeInterval(600)])
    }

    @Test("单位固定：速度用 B/s、KB/s、MB/s，累计用 B、KB、MB、GB")
    func units() {
        #expect(NXFormat.rate(0) == "0 B/s")
        #expect(NXFormat.rate(850) == "850 B/s")
        #expect(NXFormat.rate(12_345) == "12 KB/s")
        #expect(NXFormat.rate(2_345_678) == "2.3 MB/s")
        #expect(NXFormat.rate(999_700) == "1.0 MB/s")
        #expect(NXFormat.rate(nil) == "—")
        #expect(NXFormat.dataAmount(UInt64(999)) == "999 B")
        #expect(NXFormat.dataAmount(UInt64(45_600)) == "46 KB")
        #expect(NXFormat.dataAmount(UInt64(3_456_789_012)) == "3.5 GB")
        #expect(NXFormat.dataAmount(UInt64(12_300_000_000_000)) == "12 TB")
    }
}

@Suite("网络观测：验收摘要与自身网络使用")
@MainActor
struct NetworkAcceptanceTests {
    private func history() -> NetworkObservationStore {
        var sim = SimulatedNetwork()
        let store = NetworkObservationStore(mode: .simulation)
        for e in sim.history(endingAt: t0) { store.ingest(e.reading, delivery: e.delivery, at: e.date) }
        return store
    }

    @Test("摘要只含计数和时长，不含地址、接口名、信号和流量数值")
    func summaryIsMinimal() {
        let store = history()
        let text = NetworkAcceptanceSummary.text(for: store, now: t0)
        for section in 1...7 { #expect(text.contains("\n\(section). ")) }
        let forbidden = ["192.168", "10.20.", "10.255", "172.20", "2001:db8", "fe80", "02:5e", "#",
                         "en0", "en7", "utun", "awdl", "dBm", "Mbps", "GHz", "MHz", "/s", "↓", "↑"]
        for token in forbidden { #expect(!text.contains(token), "summary contains \(token)") }
        // Every recorded group is listed with its offset from the start.
        #expect(text.components(separatedBy: "\n  +").count - 1 == store.log.groups.count)
    }

    @Test("模拟历史：无重复记录、无超时读取，唤醒后旧数据被及时替换")
    func historyIsClean() {
        let store = history()
        let dup = NetworkAcceptanceSummary.duplicates(in: store.log.changes)
        #expect(dup.repeatedStates == 0 && dup.closePairs == 0)
        for s in NetworkObservationStore.polledSources { #expect(store.activity[s]?.lateReads == 0) }
        #expect(store.wakeRefresh.wakes == 1 && store.wakeRefresh.completed == 1)
        #expect(store.wakeRefresh.longest < 5)
    }

    @Test("重复检测：连续两次断开、一秒内两次同类变化")
    func duplicateDetection() {
        func change(_ id: Int, _ seconds: TimeInterval, _ kind: NetworkChange.Kind) -> NetworkChange {
            NetworkChange(id: id, at: t0.addingTimeInterval(seconds), kind: kind, source: .pathMonitor)
        }
        let changes = [change(0, 0, .disconnected(reason: nil)), change(1, 10, .disconnected(reason: nil)), change(2, 20, .connected(via: nil)),
                       change(3, 30, .dnsServers(from: [], to: [])), change(4, 30.5, .dnsServers(from: [], to: [])), change(5, 40, .sleep), change(6, 50, .wake)]
        let dup = NetworkAcceptanceSummary.duplicates(in: changes)
        #expect(dup.repeatedStates == 1)
        #expect(dup.closePairs == 1)
    }

    @Test("定时读取：迟到的读取被计数，睡眠期间的空档不算；内容未变的系统推送单独计数")
    func lateReadsAndWakeRefresh() {
        var sim = SimulatedNetwork(place: .homeWiFi)
        let store = NetworkObservationStore(mode: .simulation)
        store.refreshInterval = 5
        replay(&sim, into: store, at: t0)
        replay(&sim, into: store, at: t0.addingTimeInterval(5))
        // Timed reads repeat by design; only a repeated system push counts.
        #expect(store.activity[.pathMonitor]?.unchanged == 0)
        store.ingest(.path(sim.path()), delivery: .event, at: t0.addingTimeInterval(6))
        #expect(store.activity[.pathMonitor]?.unchanged == 1)
        replay(&sim, into: store, at: t0.addingTimeInterval(25))
        #expect(store.activity[.wireless]?.lateReads == 1)
        #expect(store.activity[.wireless]?.longestReadGap == 20)
        store.ingest(.power(.willSleep), at: t0.addingTimeInterval(26))
        store.ingest(.power(.didWake), at: t0.addingTimeInterval(3_626))
        replay(&sim, into: store, at: t0.addingTimeInterval(3_628))
        #expect(store.activity[.wireless]?.lateReads == 1)
        #expect(store.wakeRefresh.completed == 1)
        #expect(store.wakeRefresh.longest == 2)
    }

    @Test("观测期间调整刷新间隔，摘要如实写出范围")
    func intervalChangesAreReported() {
        let store = NetworkObservationStore(mode: .simulation)
        store.start(SimulatedNetworkSource(network: SimulatedNetwork(place: .homeWiFi)))
        store.refreshInterval = 15
        store.refreshInterval = 5
        #expect(store.intervalsUsed == 5...15)
        let text = NetworkAcceptanceSummary.text(for: store, now: Date())
        #expect(text.contains(L("%@ to %@, changed during observation", NXFormat.seconds(5), NXFormat.seconds(15))))
        store.stop()
    }

    @Test("一次读取失败按来源计入失败数")
    func failuresAreCounted() {
        let store = NetworkObservationStore(mode: .simulation)
        store.ingest(.counters(.unavailable(.collectionFailed)), delivery: .read, at: t0)
        store.ingest(.gatewayHardware(.unavailable(.notPresent)), delivery: .read, at: t0)
        store.ingest(.wifi(.value(WiFiReading(interfaceName: "en0", isPoweredOn: true, isAssociated: true))), delivery: .read, at: t0)
        #expect(store.activity[.interfaceCounters]?.failed == 1)
        #expect(store.activity[.neighborTable]?.unavailable == 1)
        #expect(store.activity[.neighborTable]?.unavailableReasons == [.notPresent: 1])
        #expect(store.activity[.wireless]?.partial == 1)
    }

    @Test("本进程套接字采样可用，且只统计数量")
    func processSockets() {
        let sample = ProcessSocketSample.current()
        #expect(sample != nil)
        var check = ProcessNetworkCheck()
        check.record(ProcessSocketSample(internet: 0))
        check.record(ProcessSocketSample(internet: 2, connected: 1))
        check.record(nil)
        #expect(check.samples == 3 && check.failedSamples == 1)
        #expect(check.samplesWithSockets == 1 && check.samplesWithConnections == 1)
        #expect(check.maxSockets == 2 && check.maxConnections == 1)
    }

    @Test("源码检查：观测、历史、网络页和开发预览代码不含任何发包或探测接口")
    func noSendingCodeInObservation() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let folders = ["Sources/NexusCore/NetworkObservation", "Sources/NexusCore/NetworkHistory", "Sources/NexusApp/Features/Network"]
        var files = [root.appendingPathComponent("Sources/NexusApp/App/NexusMain.swift"),
                     root.appendingPathComponent("Sources/NexusCore/Stores/NetworkMonitor.swift")]
        for f in folders {
            let dir = root.appendingPathComponent(f)
            files += try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
        }
        #expect(files.count >= 10)
        let forbidden = [#"URLSession"#, #"NWConnection"#, #"NWListener"#, #"NWBrowser"#, #"CFSocket"#, #"CFStream"#, #"\bsocket\("#,
                         #"\bsendto\("#, #"\bsendmsg\("#, #"\bconnect\("#, #"getaddrinfo"#, #"gethostbyname"#, #"DNSService"#,
                         #"SCNetworkReachabilityCreateWithName"#, #"\bProcess\("#, #"NSTask"#, #"QualityProbes"#, #"ICMPEcho"#]
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for pattern in forbidden {
                #expect(text.range(of: pattern, options: .regularExpression) == nil, "\(file.lastPathComponent) uses \(pattern)")
            }
        }
    }
}
