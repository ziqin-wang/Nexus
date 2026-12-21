import Darwin
import Foundation
import Testing
@testable import NexusCore

// Phase 2A network observation. Every test runs on fictional input: the simulated network,
// hand-written system dictionaries or synthetic kernel buffers. Nothing reads the real network.

@MainActor
private final class Harness {
    var sim: SimulatedNetwork
    let store = NetworkObservationStore(mode: .simulation)
    var now = Date(timeIntervalSince1970: 1_800_000_000)

    init(_ place: SimulatedNetwork.Place? = .homeWiFi) {
        sim = SimulatedNetwork(place: place)
        refresh()
    }

    func refresh() {
        for r in sim.refresh() { store.ingest(r, delivery: .read, at: now) }
    }

    func act(_ action: SimulatedNetwork.Action) {
        let steps = sim.perform(action)
        for s in steps { store.ingest(s.reading, at: now.addingTimeInterval(s.delay)) }
        now = now.addingTimeInterval((steps.map(\.delay).max() ?? 0) + 0.1)
    }

    func ingest(_ r: NetworkReading, after seconds: TimeInterval = 0) {
        now = now.addingTimeInterval(seconds)
        store.ingest(r, at: now)
    }

    func advance(_ s: TimeInterval) { now = now.addingTimeInterval(s) }

    var kinds: [NetworkChange.Kind] { store.log.changes.map(\.kind) }
    var groups: [NetworkChangeGroup] { store.log.groups }
}

private func has(_ kinds: [NetworkChange.Kind], _ match: (NetworkChange.Kind) -> Bool) -> Bool { kinds.contains(where: match) }

/// Every real value a snapshot holds, in standard notation.
private func exposedValues(_ s: NetworkSnapshot) -> [String] {
    var out: [String] = []
    if let c = s.configuration.value.value {
        out += [c.routerV4, c.routerV6].compactMap { $0?.exposedText }
        out += (c.addressesV4 + c.addressesV6).map(\.address.exposedText)
        out += c.dnsServers.map(\.exposedText)
        out += c.prefixesV6.map(\.network.exposedText)
    }
    if let h = s.gatewayHardware.value.value { out.append(h.exposedText) }
    return out
}

@Suite("网络观测：地址与脱敏")
struct NetworkObservationAddressTests {
    @Test("按公开地址段分类")
    func classification() {
        let cases: [(String, AddressScope)] = [
            ("192.168.1.10", .privateNetwork), ("10.1.2.3", .privateNetwork), ("172.31.0.1", .privateNetwork), ("172.32.0.1", .global),
            ("100.64.0.1", .sharedCarrier), ("100.128.0.1", .global), ("198.18.0.5", .benchmark), ("198.19.255.1", .benchmark),
            ("169.254.3.4", .linkLocal), ("127.0.0.1", .loopback), ("192.0.2.7", .documentation), ("8.8.8.8", .global), ("0.0.0.0", .unspecified),
            ("fe80::1", .linkLocal), ("fd12:3456::1", .privateNetwork), ("2001:db8::1", .documentation), ("2400:cb00::1", .global),
            ("::1", .loopback), ("::", .unspecified), ("::ffff:192.168.0.1", .privateNetwork), ("ff02::1", .multicast),
        ]
        for (text, scope) in cases {
            #expect(NetworkAddress(text)?.scope == scope, "\(text)")
        }
        #expect(NetworkAddress("fe80::1%en0")?.scope == .linkLocal)
        #expect(NetworkAddress("not an address") == nil)
        #expect(NetworkAddress("10.0.0.300") == nil)
    }

    @Test("地址类型的文本形式不含真实值")
    func textFormsHideValues() {
        let a = NetworkAddress("192.168.77.24")!
        let p = NetworkPrefix(NetworkAddress("2001:db8:77:1::1c4a")!, length: 64)
        let h = HardwareAddress("02:5e:77:00:00:01")!
        for text in [String(describing: a), String(reflecting: a), "\(a)", String(describing: [a]), String(describing: Optional(a))] {
            #expect(!text.contains("192.168"))
        }
        var dumped = ""
        dump((a, p, h), to: &dumped)
        #expect(!dumped.contains("192.168"))
        #expect(!dumped.contains("2001:db8"))
        #expect(!dumped.contains("5e"))
        #expect(!String(describing: p).contains("db8"))
        #expect(!String(describing: h).contains("02:5e"))
        #expect(a.exposedText == "192.168.77.24")
        #expect(p.network.exposedText == "2001:db8:77:1::")
        #expect(h.exposedText == "02:5e:77:00:00:01")
        #expect(h.isLocallyAdministered)
    }

    @Test("脱敏标签同值相同、换密钥不同、可切换为真实值")
    func redactor() {
        let key = Array(repeating: UInt8(1), count: 32)
        let r = NetworkRedactor(key: key)
        let a = NetworkAddress("10.20.8.1")!, b = NetworkAddress("10.20.8.2")!
        #expect(r.text(a) == r.text(NetworkAddress("10.20.8.1")!))
        #expect(r.text(a) != r.text(b))
        #expect(!r.text(a).contains("10.20"))
        #expect(r.text(a).contains("IPv4"))
        #expect(r.tag([1, 2, 3]) != NetworkRedactor(key: Array(repeating: UInt8(2), count: 32)).tag([1, 2, 3]))
        #expect(NetworkRedactor(revealsAddresses: true, key: key).text(a) == "10.20.8.1")
        // Temporary addresses in one prefix share the prefix tag.
        let p1 = NetworkPrefix(NetworkAddress("2001:db8:1:2::aaaa")!, length: 64), p2 = NetworkPrefix(NetworkAddress("2001:db8:1:2::bbbb")!, length: 64)
        #expect(p1 == p2)
        #expect(r.text(p1) == r.text(p2))
    }

    @Test("快照的整体文本形式不含真实值")
    @MainActor
    func snapshotDescriptionHidesValues() {
        let h = Harness(.homeWiFi)
        let s = h.store.snapshot
        let exposed = exposedValues(s)
        #expect(exposed.count >= 6)
        var dumped = ""
        dump(s, to: &dumped)
        for text in [String(describing: s), String(reflecting: s), dumped] {
            for value in exposed { #expect(!text.contains(value), "snapshot text leaked a value") }
        }
    }
}

@Suite("网络观测：系统数据解析")
struct NetworkObservationParsingTests {
    @Test("系统网络状态字典")
    func configurationDictionaries() {
        let r = SystemNetworkParsing.configuration(
            global4: ["PrimaryInterface": "en0", "Router": "192.168.77.1", "PrimaryService": "ABC"],
            global6: ["PrimaryInterface": "en0", "Router": "fe80::1"],
            dns: ["ServerAddresses": ["192.168.77.1", "2001:db8:77:1::1", "bogus"]],
            interface4: ["Addresses": ["192.168.77.24"], "SubnetMasks": ["255.255.255.0"]],
            interface6: ["Addresses": ["fe80::1c4a", "2001:db8:77:1::1c4a", "2001:db8:77:1::8e2f:1000"], "PrefixLength": [64, 64, 64], "Flags": [0, 1024, 0x80 | 0x10]])
        #expect(r.primaryInterface == "en0")
        #expect(r.routerV4 == NetworkAddress("192.168.77.1"))
        #expect(r.routerV6?.scope == .linkLocal)
        #expect(r.dnsServers.count == 2)
        #expect(r.addressesV4.first?.prefixLength == 24)
        #expect(r.addressesV6.count == 3)
        #expect(r.addressesV6[2].isTemporary && r.addressesV6[2].isDeprecated)
        #expect(!r.addressesV6[1].isTemporary)
        #expect(r.prefixesV6.count == 1)
        #expect(SystemNetworkParsing.prefixLength(mask: "255.255.252.0") == 22)
        let empty = SystemNetworkParsing.configuration(global4: nil, global6: nil, dns: nil, interface4: nil, interface6: nil)
        #expect(empty == .empty)
    }

    private func arpEntry(ip: [UInt8], mac: [UInt8], name: String = "en0") -> [UInt8] {
        let header = MemoryLayout<rt_msghdr>.size
        var sin = [UInt8](repeating: 0, count: 16)
        sin[0] = 16
        sin[1] = UInt8(AF_INET)
        sin.replaceSubrange(4..<8, with: ip)
        let nameBytes = Array(name.utf8)
        var sdl = [UInt8](repeating: 0, count: 20)
        sdl[0] = UInt8(8 + nameBytes.count + mac.count)
        sdl[1] = UInt8(AF_LINK)
        sdl[5] = UInt8(nameBytes.count)
        sdl[6] = UInt8(mac.count)
        sdl.replaceSubrange(8..<(8 + nameBytes.count), with: nameBytes)
        sdl.replaceSubrange((8 + nameBytes.count)..<(8 + nameBytes.count + mac.count), with: mac)
        let total = header + sin.count + sdl.count
        var msg = [UInt8](repeating: 0, count: total)
        msg[0] = UInt8(total & 0xFF)
        msg[1] = UInt8(total >> 8)
        msg.replaceSubrange(header..<(header + 16), with: sin)
        msg.replaceSubrange((header + 16)..<total, with: sdl)
        return msg
    }

    @Test("邻居表只取路由器那一条")
    func neighbourTable() {
        let router = NetworkAddress("192.168.77.1")!
        let buffer = arpEntry(ip: [192, 168, 77, 9], mac: [2, 0, 0, 0, 0, 9])
            + arpEntry(ip: [192, 168, 77, 1], mac: [])
            + arpEntry(ip: [192, 168, 77, 1], mac: [2, 0x5E, 0x77, 0, 0, 1])
        #expect(SystemNetworkParsing.neighborHardware(for: router, in: buffer)?.exposedText == "02:5e:77:00:00:01")
        #expect(SystemNetworkParsing.neighborHardware(for: NetworkAddress("192.168.77.2")!, in: buffer) == nil)
        #expect(SystemNetworkParsing.neighborHardware(for: router, in: Array(buffer.prefix(150))) == nil)
        #expect(SystemNetworkParsing.neighborHardware(for: router, in: []) == nil)
    }

    @Test("隧道接口只按名称识别，只记是否有地址")
    func tunnels() {
        #expect(NetworkInterfaceKind.isTunnelName("utun12"))
        #expect(NetworkInterfaceKind.isTunnelName("ipsec0"))
        #expect(NetworkInterfaceKind.isTunnelName("tap0"))
        #expect(!NetworkInterfaceKind.isTunnelName("utunx"))
        #expect(!NetworkInterfaceKind.isTunnelName("en0"))
        #expect(!NetworkInterfaceKind.isTunnelName("bridge0"))
        typealias E = SystemNetworkParsing.InterfaceEntry
        let list = SystemNetworkParsing.tunnels([
            E(name: "utun0", isUp: true, family: AF_INET6, bytes: [0xFE, 0x80] + Array(repeating: 0, count: 13) + [1]),
            E(name: "en0", isUp: true, family: AF_INET, bytes: [10, 0, 0, 2]),
            E(name: "utun4", isUp: true, family: AF_INET, bytes: [10, 255, 8, 2]),
            E(name: "utun5", isUp: false, family: AF_INET, bytes: [10, 255, 9, 2]),
            E(name: "utun6", isUp: true, family: AF_INET6, bytes: [0xFD, 0x12] + Array(repeating: 0, count: 13) + [1]),
        ])
        #expect(list.map(\.name) == ["utun0", "utun4", "utun5", "utun6"])
        #expect(list.map(\.isActive) == [false, true, false, true])
        #expect(NetworkInterfaceRef(name: "utun3", kind: .other).kind == .tunnel)
    }

    @Test("Wi-Fi 枚举按原始值映射")
    func wirelessMapping() {
        #expect(SystemNetworkParsing.band(2) == .ghz5)
        #expect(SystemNetworkParsing.band(0) == nil)
        #expect(SystemNetworkParsing.width(3) == 80)
        #expect(SystemNetworkParsing.standard(6) == .ax)
        #expect(SystemNetworkParsing.security(11) == .personal)
        #expect(SystemNetworkParsing.security(0) == .open)
        #expect(SystemNetworkParsing.security(Int.max) == nil)
    }
}

@Suite("网络观测：快照与变化")
@MainActor
struct NetworkObservationChangeTests {
    @Test("首次读取不算变化")
    func initialReadingsAreNotChanges() {
        let h = Harness(.homeWiFi)
        h.advance(5)
        h.refresh()
        #expect(h.store.log.changes.isEmpty)
        #expect(h.store.snapshot.isConnected)
        #expect(h.store.snapshot.epoch == 0)
    }

    @Test("从 Wi-Fi 切换到有线是一组变化，换代一次")
    func wifiToWired() {
        let h = Harness(.homeWiFi)
        h.advance(30)
        h.act(.join(.officeEthernet))
        h.advance(1)
        h.refresh()
        #expect(h.groups.count == 1)
        let g = h.groups[0]
        guard case .primaryInterface(let from, let to) = g.headline.kind else { Issue.record("headline \(g.headline.kind)"); return }
        #expect(from?.kind == .wifi && to?.kind == .wiredEthernet)
        #expect(has(h.kinds) { if case .router(.v4, _, _) = $0 { true } else { false } })
        #expect(has(h.kinds) { if case .dnsServers = $0 { true } else { false } })
        #expect(has(h.kinds) { if case .ipv6Prefixes(_, let to) = $0 { to.isEmpty } else { false } })
        #expect(has(h.kinds) { $0 == .wifiAssociation(joined: false) })
        #expect(!has(h.kinds) { if case .disconnected = $0 { true } else { false } })
        #expect(h.store.snapshot.epoch >= 1)
        #expect(NetworkOverview(h.store.snapshot).title == NetworkInterfaceKind.wiredEthernet.title)
    }

    @Test("断开到恢复的时长直接测得")
    func outageIsMeasured() {
        let h = Harness(.homeWiFi)
        h.advance(10)
        h.act(.disconnect)
        #expect(NetworkOverview(h.store.snapshot).status == .disconnected)
        h.advance(40)
        h.act(.join(.homeWiFi))
        let connected = h.store.log.changes.first { if case .connected = $0.kind { true } else { false } }
        #expect(connected != nil)
        #expect(abs((connected?.outage ?? 0) - 40.3) < 0.01)
        #expect(h.groups.count == 2)
        #expect(h.groups[0].headline.kind == .disconnected(reason: .notAvailable))
        #expect(h.groups[1].timing != nil)
    }

    @Test("唤醒后的就绪时间只在路径和配置都重新报告后计算")
    func readinessAfterWake() {
        let h = Harness(.homeWiFi)
        h.act(.sleep)
        #expect(h.store.snapshot.isAsleep)
        #expect(NetworkOverview(h.store.snapshot).status == .asleep)
        h.advance(600)
        let wake = h.sim.perform(.wake)
        h.ingest(wake[0].reading)
        #expect(NetworkOverview(h.store.snapshot).status == .waking)
        h.ingest(.configuration(h.sim.configuration()), after: 1)
        #expect(!has(h.kinds) { if case .readyAfterWake = $0 { true } else { false } })
        h.ingest(.path(h.sim.path()), after: 2)
        let ready = h.store.log.changes.compactMap { c -> Double? in if case .readyAfterWake(let s) = c.kind { s } else { nil } }
        #expect(ready == [3])
        #expect(h.groups.count == 2)
        #expect(h.groups[0].headline.kind == .sleep)
        #expect(h.groups[1].headline.kind == .wake)
        #expect(h.groups[1].timing != nil)
        #expect(NetworkOverview(h.store.snapshot).status == .connected)
    }

    @Test("唤醒后 NEXUS 自己重读的路径不算就绪，系统推送才算")
    func readinessNeedsSystemPush() {
        let h = Harness(.homeWiFi)
        h.act(.sleep)
        h.advance(30)
        _ = h.sim.perform(.wake)
        h.ingest(.power(.didWake))
        // The immediate refresh after the wake re-reads the monitor's last known path.
        h.store.ingest(.path(h.sim.path()), delivery: .read, at: h.now.addingTimeInterval(0.05))
        h.store.ingest(.configuration(h.sim.configuration()), delivery: .read, at: h.now.addingTimeInterval(0.05))
        #expect(!has(h.kinds) { if case .readyAfterWake = $0 { true } else { false } })
        h.store.ingest(.path(h.sim.path()), delivery: .event, at: h.now.addingTimeInterval(1.2))
        let ready = h.store.log.changes.compactMap { c -> Double? in if case .readyAfterWake(let s) = c.kind { s } else { nil } }
        #expect(ready.count == 1 && abs(ready[0] - 1.2) < 0.001)
    }

    @Test("IPv6 临时地址轮换不算变化，前缀变化才算")
    func temporaryRotation() {
        let h = Harness(.homeWiFi)
        var c = h.sim.configuration()
        c.addressesV6[2] = InterfaceAddress(NetworkAddress("2001:db8:77:1::9999")!, prefixLength: 64, isTemporary: true)
        h.ingest(.configuration(c), after: 3600)
        #expect(h.store.log.changes.isEmpty)
        c.addressesV6 = [InterfaceAddress(NetworkAddress("2001:db8:78:1::1c4a")!, prefixLength: 64)]
        h.ingest(.configuration(c), after: 10)
        #expect(has(h.kinds) { if case .ipv6Prefixes(let a, let b) = $0 { a.count == 1 && b.count == 1 && a != b } else { false } })
    }

    @Test("读取失败既不产生变化，也不抹掉已知值")
    func unknownIsNotAChange() {
        let h = Harness(.homeWiFi)
        h.ingest(.wifi(.unavailable(.collectionFailed)), after: 5)
        h.ingest(.gatewayHardware(.unavailable(.awaitingSample)), after: 0)
        #expect(h.store.log.changes.isEmpty)
        h.act(.roam)
        h.advance(5)
        h.refresh()
        #expect(has(h.kinds) { if case .wifiChannel(let a, let b) = $0 { a?.number == 36 && b?.number == 149 } else { false } })
    }

    @Test("同一路由器地址换了设备会被记录")
    func routerDeviceChange() {
        let h = Harness(.homeWiFi)
        h.ingest(.gatewayHardware(.value(HardwareAddress("02:5e:77:00:00:99")!)), after: 5)
        #expect(h.kinds.count == 1)
        guard case .gatewayHardware = h.kinds.first else { Issue.record("expected hardware change"); return }
        #expect(h.store.snapshot.epoch == 1)
    }

    @Test("隧道：默认路由进入隧道被记录，空闲隧道接口不计")
    func tunnelRoute() {
        let h = Harness(.homeWiFi)
        #expect(h.store.snapshot.activeTunnels.isEmpty)
        #expect((h.store.snapshot.tunnels.value.value ?? []).count == 4)
        h.advance(10)
        h.act(.tunnel(true))
        #expect(has(h.kinds) { $0 == .tunnelRoute(viaTunnel: true) })
        #expect(has(h.kinds) { $0 == .activeTunnels(from: 0, to: 1) })
        #expect(h.store.snapshot.isDefaultRouteViaTunnel)
        let overview = NetworkOverview(h.store.snapshot)
        #expect(overview.title == NetworkInterfaceKind.wifi.title)
        #expect(overview.facts.contains(L("Default route via tunnel interface")))
        h.advance(30)
        h.act(.tunnel(false))
        #expect(has(h.kinds) { $0 == .tunnelRoute(viaTunnel: false) })
    }

    @Test("切到手机热点：计费网络如实记录")
    func meteredHotspot() {
        let h = Harness(.homeWiFi)
        h.advance(10)
        h.act(.join(.phoneHotspot))
        #expect(has(h.kinds) { $0 == .metered(true) || $0 == .connected(via: NetworkInterfaceRef(name: "en0", kind: .wifi)) })
        #expect(h.store.snapshot.path.value.value?.isExpensive == true)
        #expect(NetworkOverview(h.store.snapshot).facts.contains(L("Metered")))
    }

    @Test("相隔超过窗口的变化分成两组")
    func groupingWindow() {
        var log = NetworkChangeLog()
        let t = Date(timeIntervalSince1970: 0)
        log.record([.metered(true)], at: t, source: .pathMonitor, epoch: 0)
        log.record([.lowDataMode(true)], at: t.addingTimeInterval(4), source: .pathMonitor, epoch: 0)
        log.record([.metered(false)], at: t.addingTimeInterval(10), source: .pathMonitor, epoch: 0)
        #expect(log.groups.map(\.changes.count) == [2, 1])
        log.record([.sleep], at: t.addingTimeInterval(11), source: .power, epoch: 0)
        log.record([.wake], at: t.addingTimeInterval(12), source: .power, epoch: 1)
        #expect(log.groups.count == 4)
    }

    @Test("信号等级边界")
    func signalLevels() {
        #expect(SignalLevel(rssi: -60) == .good)
        #expect(SignalLevel(rssi: -61) == .fair)
        #expect(SignalLevel(rssi: -70) == .fair)
        #expect(SignalLevel(rssi: -71) == .weak)
        #expect(SignalLevel(rssi: -80) == .weak)
        #expect(SignalLevel(rssi: -81) == .poor)
    }

    @Test("链路：被动模式下互联网显示“未检测”，断开时各段如实为空")
    func chainStages() {
        let h = Harness(.homeWiFi)
        let r = NetworkRedactor()
        let chain = NetworkStage.chain(h.store.snapshot, redactor: r)
        #expect(chain.map(\.id) == NetworkStage.ID.allCases)
        #expect(chain.first { $0.id == .internet }?.condition == .notChecked)
        #expect(chain.first { $0.id == .link }?.condition == .normal)
        h.act(.weakenSignal)
        h.advance(5)
        h.refresh()
        #expect(NetworkStage.chain(h.store.snapshot, redactor: r).first { $0.id == .link }?.condition == .attention)
        h.act(.disconnect)
        let down = NetworkStage.chain(h.store.snapshot, redactor: r)
        #expect(down.filter { $0.id != .device }.allSatisfy { $0.condition == .absent })
    }

    @Test("所有界面文字在脱敏时不含真实值")
    func presentationIsRedacted() {
        let h = Harness(.homeWiFi)
        h.advance(30)
        h.act(.join(.officeEthernet))
        h.advance(30)
        h.act(.join(.homeWiFi))
        h.ingest(.gatewayHardware(.value(HardwareAddress("02:5e:77:00:00:99")!)), after: 6)
        let r = NetworkRedactor()
        let s = h.store.snapshot
        var texts: [String] = []
        let overview = NetworkOverview(s)
        texts += [overview.title, overview.detail] + overview.facts
        for stage in NetworkStage.chain(s, redactor: r) { texts += [stage.title, stage.value, stage.caption] }
        for id in NetworkStage.ID.allCases {
            for f in NetworkFact.facts(for: id, in: s, redactor: r) { texts += [f.label, f.value, f.note ?? ""] }
        }
        for c in h.store.log.changes { texts += [c.title(r), c.detail(r) ?? ""] }
        var exposed = Set(exposedValues(s))
        // Values seen earlier in the session, from the change log.
        for c in h.store.log.changes {
            switch c.kind {
            case .router(_, let a, let b): exposed.formUnion([a, b].compactMap { $0?.exposedText })
            case .dnsServers(let a, let b), .ipv4Address(let a, let b): exposed.formUnion((a + b).map(\.exposedText))
            case .gatewayHardware(let a, let b): exposed.formUnion([a.exposedText, b.exposedText])
            default: break
            }
        }
        #expect(exposed.count >= 8)
        for text in texts {
            for value in exposed { #expect(!text.contains(value), "a presentation string leaked a value") }
        }
        let revealed = NetworkRedactor(revealsAddresses: true)
        #expect(NetworkFact.facts(for: .dns, in: s, redactor: revealed).contains { $0.value == "192.168.77.1" })
    }

    @Test("模拟历史：顺序、分组和唤醒就绪时间可复现")
    func simulatedHistory() {
        func run() -> (NetworkObservationStore, SimulatedNetwork) {
            var sim = SimulatedNetwork()
            let store = NetworkObservationStore(mode: .simulation)
            let end = Date(timeIntervalSince1970: 1_800_000_000)
            for e in sim.history(endingAt: end) { store.ingest(e.reading, delivery: e.delivery, at: e.date) }
            return (store, sim)
        }
        let (store, sim) = run()
        let heads = store.log.groups.map(\.headline.kind)
        #expect(heads.count == 5)
        #expect(heads[0] == .disconnected(reason: .notAvailable))
        #expect(heads[1] == .sleep)
        #expect(heads[2] == .wake)
        #expect(heads[3] == .tunnelRoute(viaTunnel: true))
        if case .wifiChannel = heads[4] {} else { Issue.record("last group \(heads[4])") }
        #expect(store.log.groups[2].timing != nil)
        #expect(sim.place == .homeWiFi && sim.isTunnelUp)
        #expect(store.series.rssi.count > 100)
        #expect(store.series.linkDownload.count > 300)
        // No link traffic is drawn between leaving the office and joining home Wi-Fi.
        let end = Date(timeIntervalSince1970: 1_800_000_000), start = end.addingTimeInterval(-42 * 60)
        let offline = start.addingTimeInterval(12 * 60 + 1)...start.addingTimeInterval(26 * 60)
        #expect(!store.series.linkDownload.contains { offline.contains($0.date) })
        #expect(store.snapshot.isDefaultRouteViaTunnel)
        #expect(store.series.link.map(\.state) == [.wired, .offline, .asleep, .offline, .wifi])
        let again = run().0
        #expect(again.log == store.log)
        #expect(again.series == store.series)
    }

    @Test("实时循环：模拟数据源经主线程投递，刷新、操作和停止都生效")
    func liveLoop() async throws {
        let store = NetworkObservationStore(mode: .simulation)
        store.refreshInterval = 0.2
        let source = SimulatedNetworkSource(network: SimulatedNetwork(place: .homeWiFi))
        store.start(source)
        // Other suites share the main actor; wait for the reads instead of a fixed time.
        for _ in 0..<40 where store.cost.refreshes < 2 { try await Task.sleep(for: .milliseconds(100)) }
        #expect(store.isRunning)
        #expect(store.snapshot.isConnected)
        #expect(store.snapshot.mode == .simulation)
        #expect((store.activity[.wireless]?.reads ?? 0) >= 2)
        #expect(store.cost.refreshes >= 2)
        #expect(store.cost.processNetwork.samples == store.cost.refreshes)
        #expect(store.delivery.count > 0)
        source.perform(.disconnect)
        for _ in 0..<40 where store.snapshot.isConnected { try await Task.sleep(for: .milliseconds(100)) }
        #expect(!store.snapshot.isConnected)
        #expect(store.log.groups.last?.headline.kind == .disconnected(reason: .notAvailable))
        store.stop()
        let reads = store.activity[.wireless]?.reads ?? 0
        try await Task.sleep(for: .milliseconds(600))
        #expect(!store.isRunning)
        #expect(store.activity[.wireless]?.reads == reads)
    }

    @Test("采集开销：CPU 时间按来源累计")
    func costMeter() {
        let meter = ObservationCostMeter()
        let v = meter.measure(.wireless) { (0..<20_000).reduce(0, &+) }
        #expect(v > 0)
        #expect((meter.cpuSeconds[.wireless] ?? 0) > 0)
        #expect(meter.cpuSeconds[.neighborTable] == nil)
    }
}
