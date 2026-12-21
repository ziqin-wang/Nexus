import Foundation

/// A fictional network for tests and the development preview. Addresses are made up; nothing
/// here reads the real network. Actions produce readings in the order and with the small delays
/// macOS typically reports them in, so partial updates are exercised too.
public struct SimulatedNetwork: Sendable {
    public enum Place: String, Sendable, CaseIterable {
        case homeWiFi, officeEthernet, phoneHotspot

        public var title: String {
            switch self {
            case .homeWiFi: L("Home Wi-Fi")
            case .officeEthernet: L("Office wired network")
            case .phoneHotspot: L("Phone hotspot")
            }
        }
    }

    public enum Action: Sendable, Equatable {
        case join(Place)
        case disconnect
        case roam
        case weakenSignal
        case restoreSignal
        case tunnel(Bool)
        case sleep
        case wake
    }

    public private(set) var place: Place?
    public private(set) var isTunnelUp = false
    public private(set) var isAsleep = false
    private var signalPenalty = 0
    private var channelIndex = 0
    private var step = 0
    private var rng: SplitMix64
    /// Cumulative counters per interface. `awdl0` stands in for a virtual peer-to-peer link that
    /// is busy now and then even with no network connection.
    private var counterTable: [String: ByteCount] = [
        "en0": ByteCount(received: 4_200_000_000, sent: 610_000_000),
        "en7": ByteCount(received: 950_000_000, sent: 120_000_000),
        "awdl0": ByteCount(received: 2_400_000, sent: 1_900_000),
    ]

    public init(place: Place? = .homeWiFi, seed: UInt64 = 7) {
        self.place = place
        rng = SplitMix64(seed: seed)
    }

    // MARK: Places (fictional)

    private struct Spec {
        var interface: NetworkInterfaceRef
        var address: String
        var mask: String
        var router: String
        var prefix6: String?
        var dns: [String]
        var hardware: String
        var expensive = false
        var channels: [WiFiChannel] = []
        var rssi = 0
        var noise = -92
        var rate = 0.0
        var standard: WiFiStandard?
    }

    private func spec(_ place: Place) -> Spec {
        switch place {
        case .homeWiFi:
            Spec(interface: NetworkInterfaceRef(name: "en0", kind: .wifi), address: "192.168.77.24", mask: "255.255.255.0", router: "192.168.77.1",
                 prefix6: "2001:db8:77:1", dns: ["192.168.77.1", "2001:db8:77:1::1"], hardware: "02:5e:77:00:00:01",
                 channels: [WiFiChannel(number: 36, band: .ghz5, widthMHz: 80), WiFiChannel(number: 149, band: .ghz5, widthMHz: 80)],
                 rssi: -56, noise: -93, rate: 1200, standard: .ax)
        case .officeEthernet:
            Spec(interface: NetworkInterfaceRef(name: "en7", kind: .wiredEthernet), address: "10.20.8.57", mask: "255.255.252.0", router: "10.20.8.1",
                 prefix6: nil, dns: ["10.20.0.53", "10.20.0.54"], hardware: "02:5e:20:00:00:01")
        case .phoneHotspot:
            Spec(interface: NetworkInterfaceRef(name: "en0", kind: .wifi), address: "172.20.10.3", mask: "255.255.255.240", router: "172.20.10.1",
                 prefix6: "2001:db8:aa:7", dns: ["172.20.10.1"], hardware: "02:5e:aa:00:00:01", expensive: true,
                 channels: [WiFiChannel(number: 6, band: .ghz2, widthMHz: 20), WiFiChannel(number: 11, band: .ghz2, widthMHz: 20)],
                 rssi: -63, noise: -90, rate: 144, standard: .n)
        }
    }

    private static let tunnel = NetworkInterfaceRef(name: "utun5", kind: .tunnel)

    // MARK: Readings

    public func path() -> NetworkPathReading {
        guard let place, !isAsleep else {
            return NetworkPathReading(connectivity: .unsatisfied, unsatisfiedReason: .notAvailable, interfaces: [], supportsIPv4: false, supportsIPv6: false, supportsDNS: false)
        }
        let s = spec(place)
        let interfaces = isTunnelUp ? [Self.tunnel, s.interface] : [s.interface]
        return NetworkPathReading(connectivity: .satisfied, interfaces: interfaces, supportsIPv4: true, supportsIPv6: s.prefix6 != nil,
                                  supportsDNS: true, isExpensive: s.expensive)
    }

    public func configuration(includingIPv6: Bool = true) -> NetworkConfigurationReading {
        guard let place, !isAsleep else { return .empty }
        let s = spec(place)
        var r = NetworkConfigurationReading()
        r.primaryInterface = isTunnelUp ? Self.tunnel.name : s.interface.name
        r.routerV4 = NetworkAddress(isTunnelUp ? "10.255.8.1" : s.router)
        r.addressesV4 = isTunnelUp
            ? [InterfaceAddress(NetworkAddress("10.255.8.2")!, prefixLength: 32)]
            : [InterfaceAddress(NetworkAddress(s.address)!, prefixLength: SystemNetworkParsing.prefixLength(mask: s.mask))]
        r.dnsServers = (isTunnelUp ? ["10.255.0.53"] : s.dns).compactMap(NetworkAddress.init)
        if includingIPv6, let p = s.prefix6 {
            r.primaryInterfaceV6 = s.interface.name
            r.routerV6 = NetworkAddress("fe80::1")
            r.addressesV6 = [
                InterfaceAddress(NetworkAddress("fe80::1c4a:2b0f:9e31:7d02")!, prefixLength: 64),
                InterfaceAddress(NetworkAddress("\(p)::1c4a")!, prefixLength: 64),
                InterfaceAddress(NetworkAddress("\(p)::8e2f:\(String(step / 720 % 9000 + 1000, radix: 16))")!, prefixLength: 64, isTemporary: true),
            ]
        } else if !includingIPv6 {
            r.dnsServers = r.dnsServers.filter { $0.family == .v4 }
        }
        return r
    }

    public func tunnels() -> [TunnelInterface] {
        // macOS keeps a few idle tunnel interfaces with link-local addresses only.
        var list = (0...3).map { TunnelInterface(name: "utun\($0)", isUp: true, hasIPv4: false, hasRoutableIPv6: false) }
        if isTunnelUp { list.append(TunnelInterface(name: Self.tunnel.name, isUp: true, hasIPv4: true, hasRoutableIPv6: false)) }
        return list
    }

    public mutating func wifi() -> WiFiReading {
        guard let place, case let s = spec(place), s.interface.kind == .wifi else {
            return WiFiReading(interfaceName: "en0", isPoweredOn: true, isAssociated: false)
        }
        let wave = Int((sin(Double(step) / 9) * 3).rounded())
        let jitter = Int(rng.next() % 5) - 2
        let rssi = s.rssi - signalPenalty + wave + jitter
        let rate = max(6, (s.rate * (1 - Double(signalPenalty) / 40) + Double(Int(rng.next() % 60)) - 30).rounded())
        return WiFiReading(interfaceName: s.interface.name, isPoweredOn: true, isAssociated: true, rssi: rssi, noise: s.noise + Int(rng.next() % 3) - 1,
                           transmitRate: rate, channel: s.channels[channelIndex % s.channels.count], standard: s.standard, security: .personal)
    }

    /// Advances the counters by `seconds` and reads them. Only the interface carrying the
    /// connection moves while connected; nothing does while asleep. Traffic through the tunnel
    /// is counted on the tunnel and again, encapsulated, on the physical link, as macOS does.
    public mutating func counters(after seconds: TimeInterval) -> [InterfaceCounter] {
        func add(_ name: String, _ received: Double, _ sent: Double) {
            counterTable[name, default: ByteCount()] += ByteCount(received: UInt64(max(0, received)), sent: UInt64(max(0, sent)))
        }
        if !isAsleep, seconds > 0 {
            if rng.next() % 6 == 0 { add("awdl0", Double(rng.next() % 3_000) * seconds, Double(rng.next() % 2_000) * seconds) }
            if let place {
                let burst = rng.next() % 9 == 0 ? Double(rng.next() % 4_000_000) : 0
                let base = Double(rng.next() % 180_000) + 20_000
                let received = (base + burst) * seconds, sent = (base / 5 + burst / 12) * seconds
                let link = spec(place).interface.name
                if isTunnelUp {
                    // Most traffic goes through the tunnel; some bypasses it.
                    add(Self.tunnel.name, received * 0.9, sent * 0.9)
                    add(link, received * 0.9 * 1.06 + received * 0.1, sent * 0.9 * 1.06 + sent * 0.1)
                } else {
                    add(link, received, sent)
                }
            }
        }
        return counterTable.keys.sorted().map { InterfaceCounter(name: $0, received: counterTable[$0]!.received, sent: counterTable[$0]!.sent) }
    }

    /// What one refresh reads, `seconds` after the previous one.
    public mutating func refresh(after seconds: TimeInterval = 5) -> [NetworkReading] {
        step += 1
        var out: [NetworkReading] = [.path(path()), .configuration(configuration()), .tunnels(tunnels()), .wifi(.value(wifi()))]
        if let place, !isAsleep, !isTunnelUp {
            out.append(.gatewayHardware(HardwareAddress(spec(place).hardware).map(Measured.value) ?? .unavailable(.awaitingSample)))
        } else {
            out.append(.gatewayHardware(.unavailable(.notPresent)))
        }
        out.append(.counters(.value(counters(after: seconds))))
        return out
    }

    /// Readings an action produces, each after a delay in seconds.
    public mutating func perform(_ action: Action) -> [(delay: TimeInterval, reading: NetworkReading)] {
        switch action {
        case .join(let next):
            let wasConnected = place != nil
            let wired = spec(next).interface.kind == .wiredEthernet
            var steps: [(TimeInterval, NetworkReading)] = []
            var t: TimeInterval = 0
            if wasConnected && !wired {
                // Leaving one Wi-Fi network for another drops the path for a moment.
                place = nil
                steps += [(0, .path(path())), (0.1, .configuration(configuration()))]
                t = 1.6
            }
            place = next
            channelIndex = 0
            steps += [(t, .path(path())), (t + 0.2, .configuration(configuration(includingIPv6: false))), (t + 1.6, .configuration(configuration()))]
            return steps
        case .disconnect:
            place = nil
            isTunnelUp = false
            counterTable[Self.tunnel.name] = nil
            return [(0, .path(path())), (0.15, .configuration(configuration())), (0.2, .tunnels(tunnels()))]
        case .roam:
            channelIndex += 1
            return []
        case .weakenSignal:
            signalPenalty = 22
            return []
        case .restoreSignal:
            signalPenalty = 0
            return []
        case .tunnel(let up):
            guard place != nil else { return [] }
            isTunnelUp = up
            // The tunnel interface comes and goes with the tunnel, its counters starting from zero.
            counterTable[Self.tunnel.name] = up ? ByteCount() : nil
            return [(0, .tunnels(tunnels())), (0.3, .path(path())), (0.5, .configuration(configuration()))]
        case .sleep:
            isAsleep = true
            return [(0, .power(.willSleep))]
        case .wake:
            isAsleep = false
            return [(0, .power(.didWake)), (1.4, .path(path())), (2.1, .configuration(configuration()))]
        }
    }

    /// About forty minutes of fictional history ending at `end`, for a preview that is not empty
    /// at launch: an office wired network, leaving, sleep, home Wi-Fi, a tunnel, a weak-signal
    /// spell and a channel change. Leaves the network in its final state.
    public mutating func history(endingAt end: Date, refreshInterval: TimeInterval = 5) -> [(date: Date, reading: NetworkReading, delivery: NetworkDelivery)] {
        let start = end.addingTimeInterval(-42 * 60)
        var out: [(Date, NetworkReading, NetworkDelivery)] = []
        place = .officeEthernet
        isTunnelUp = false
        isAsleep = false
        let script: [(minute: Double, action: Action)] = [
            (12, .disconnect), (12.5, .sleep), (26, .wake), (26.05, .join(.homeWiFi)), (31, .tunnel(true)),
            (35, .weakenSignal), (38, .restoreSignal), (40, .roam),
        ]
        var next = 0
        var t: TimeInterval = 0
        while t <= 42 * 60 {
            while next < script.count, script[next].minute * 60 <= t {
                let at = start.addingTimeInterval(script[next].minute * 60)
                for s in perform(script[next].action) { out.append((at.addingTimeInterval(s.delay), s.reading, .event)) }
                next += 1
            }
            if !isAsleep {
                for r in refresh(after: refreshInterval) { out.append((start.addingTimeInterval(t), r, .read)) }
            }
            t += refreshInterval
        }
        // Stable order for equal times: actions are listed before the refresh that follows them.
        return out.enumerated().sorted { $0.element.0 != $1.element.0 ? $0.element.0 < $1.element.0 : $0.offset < $1.offset }
            .map { (date: $0.element.0, reading: $0.element.1, delivery: $0.element.2) }
    }
}

/// Deterministic pseudo-random numbers so simulations and tests repeat exactly.
struct SplitMix64: Sendable {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Delivers a `SimulatedNetwork` through the same path as the system source.
public final class SimulatedNetworkSource: NetworkObservationSource, @unchecked Sendable {
    public let mode = AppMode.simulation
    public let meter = ObservationCostMeter()
    private let network: LockedValue<SimulatedNetwork>
    private let sink = LockedValue<NetworkReadingSink?>(nil)
    private let lastRefresh = LockedValue<Date?>(nil)

    public init(network: SimulatedNetwork = SimulatedNetwork()) {
        self.network = LockedValue(network)
    }

    public var current: SimulatedNetwork { network.value }

    public func start(_ sink: NetworkReadingSink) {
        self.sink.set(sink)
        let first = network.withLock { n in [NetworkReading.path(n.path()), .configuration(n.configuration())] }
        for r in first { sink.send(r, .event) }
    }

    public func refresh() {
        guard let sink = sink.value else { return }
        let now = Date()
        let seconds = lastRefresh.withLock { last in defer { last = now }; return last.map { now.timeIntervalSince($0) } ?? 5 }
        let readings = meter.measure(.wireless) { network.withLock { $0.refresh(after: seconds) } }
        for r in readings { sink.send(r, .read) }
    }

    public func perform(_ action: SimulatedNetwork.Action) {
        guard let sink = sink.value else { return }
        let steps = network.withLock { $0.perform(action) }
        for s in steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + s.delay) { sink.send(s.reading, .event) }
        }
    }

    public func stop() { sink.set(nil) }
}
