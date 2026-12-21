import Foundation

// Text and states for the network page, the dashboard card and the menu bar. Everything here is
// a direct description of readings; nothing is inferred about causes.

/// Wi-Fi signal level on a fixed, documented scale.
public enum SignalLevel: Int, Sendable, Comparable {
    case poor, weak, fair, good

    public init(rssi: Int) {
        switch rssi {
        case (-60)...: self = .good
        case (-70)...: self = .fair
        case (-80)...: self = .weak
        default: self = .poor
        }
    }

    public var title: String {
        switch self {
        case .good: L("Good")
        case .fair: L("Fair")
        case .weak: L("Weak")
        case .poor: L("Poor")
        }
    }

    public static func < (l: SignalLevel, r: SignalLevel) -> Bool { l.rawValue < r.rawValue }

    public static var scale: String {
        L("Levels follow a common rule of thumb: −60 dBm or stronger good, −60 to −70 fair, −70 to −80 weak, weaker than −80 poor.")
    }
}

public struct NetworkOverview: Sendable, Equatable {
    public enum Status: Sendable, Equatable {
        case waiting, connected, disconnected, asleep, waking
    }

    public var status: Status
    public var title: String
    public var detail: String
    /// The physical link (Wi-Fi, wired, cellular), even when the default route uses a tunnel.
    public var link: NetworkInterfaceRef?
    public var signal: SignalLevel?
    public var facts: [String]

    public init(_ s: NetworkSnapshot) {
        facts = []
        signal = nil
        link = nil
        if s.isAsleep {
            status = .asleep
            title = L("Mac is asleep")
            detail = L("Observation resumes on wake.")
            return
        }
        guard let path = s.path.value.value else {
            status = .waiting
            title = L("Waiting for the system")
            detail = L("No network report yet.")
            return
        }
        if s.isFromBeforeWake(s.path.observedAt) {
            status = .waking
            title = L("Woke up")
            detail = L("Waiting for the system to report the network again.")
            return
        }
        guard path.connectivity == .satisfied else {
            status = .disconnected
            title = L("Not connected")
            detail = path.connectivity == .requiresConnection ? L("A connection must be brought up first.") : (path.unsatisfiedReason ?? .notAvailable).title
            return
        }
        status = .connected
        let physical = s.physicalLink ?? s.primaryInterface
        link = physical
        title = physical?.kind.title ?? L("Connected")

        var parts: [String] = []
        if physical?.kind == .wifi, let w = s.currentWiFi {
            if let ch = w.channel {
                if let band = ch.band { parts.append(band.title) }
                parts.append(L("Channel %@", String(ch.number)))
            }
            if let std = w.standard { parts.append(std.title) }
            if let rssi = w.rssi {
                let level = SignalLevel(rssi: rssi)
                signal = level
                parts.append(L("Signal %@ (%@ dBm)", level.title, String(rssi)))
            }
        } else if let physical {
            parts.append(L("Interface %@", physical.name))
        }
        detail = parts.joined(separator: " · ")

        var f: [String] = []
        let families = [path.supportsIPv4 ? "IPv4" : nil, path.supportsIPv6 ? "IPv6" : nil].compactMap { $0 }
        if !families.isEmpty { f.append(families.joined(separator: " + ")) }
        if let dns = s.configuration.value.value?.dnsServers, !dns.isEmpty { f.append(L("DNS servers: %@", String(dns.count))) }
        if s.isDefaultRouteViaTunnel { f.append(L("Default route via tunnel interface")) }
        if path.isExpensive { f.append(L("Metered")) }
        if path.isConstrained { f.append(L("Low Data Mode")) }
        facts = f
    }
}

/// One stage of the visual chain. Display only: the order is not used to judge anything.
public struct NetworkStage: Sendable, Equatable, Identifiable {
    public enum ID: String, Sendable, CaseIterable {
        case device, link, router, dns, internet
    }

    public enum Condition: Sendable, Equatable {
        /// Reported and unremarkable.
        case normal
        /// Reported, and worth a look (weak signal, no router, no resolver).
        case attention
        /// Not present on the current network.
        case absent
        /// NEXUS does not check this in passive mode.
        case notChecked
        case waiting
    }

    public var id: ID
    public var title: String
    public var value: String
    public var caption: String
    public var condition: Condition
    public var symbol: String

    public static func chain(_ s: NetworkSnapshot, redactor: NetworkRedactor) -> [NetworkStage] {
        let summary = NetworkOverview(s)
        let connected = summary.status == .connected
        let config = s.configuration.value.value
        var out: [NetworkStage] = []

        out.append(NetworkStage(id: .device, title: L("This Mac"), value: s.isAsleep ? L("Asleep") : L("Awake"),
                                caption: s.primaryInterface.map { L("Default route: %@", $0.name) } ?? L("No default route"),
                                condition: s.isAsleep ? .waiting : .normal, symbol: "laptopcomputer"))

        let link = summary.link
        if !connected {
            out.append(NetworkStage(id: .link, title: L("Link"), value: summary.status == .disconnected ? L("Not connected") : "—",
                                    caption: summary.detail, condition: summary.status == .disconnected ? .absent : .waiting, symbol: "wifi.slash"))
        } else if link?.kind == .wifi, let w = s.currentWiFi, let rssi = w.rssi {
            let level = SignalLevel(rssi: rssi)
            out.append(NetworkStage(id: .link, title: L("Wi-Fi"), value: "\(rssi) dBm",
                                    caption: [level.title, w.channel?.band?.title].compactMap { $0 }.joined(separator: " · "),
                                    condition: level >= .fair ? .normal : .attention, symbol: "wifi"))
        } else {
            out.append(NetworkStage(id: .link, title: link?.kind.title ?? L("Link"), value: L("Connected"),
                                    caption: link?.name ?? "", condition: .normal, symbol: link?.kind.symbol ?? "network"))
        }

        if !connected {
            out.append(NetworkStage(id: .router, title: L("Router"), value: "—", caption: "", condition: summary.status == .disconnected ? .absent : .waiting, symbol: "wifi.router"))
        } else if let router = config?.routerV4 ?? config?.routerV6 {
            out.append(NetworkStage(id: .router, title: L("Router"), value: L("Address known"), caption: redactor.text(router),
                                    condition: .normal, symbol: "wifi.router"))
        } else {
            out.append(NetworkStage(id: .router, title: L("Router"), value: L("None reported"), caption: L("The system lists no default router."),
                                    condition: .attention, symbol: "wifi.router"))
        }

        let servers = config?.dnsServers ?? []
        if !connected {
            out.append(NetworkStage(id: .dns, title: L("DNS"), value: "—", caption: "", condition: summary.status == .disconnected ? .absent : .waiting, symbol: "character.book.closed"))
        } else if servers.isEmpty {
            out.append(NetworkStage(id: .dns, title: L("DNS"), value: L("None reported"), caption: L("The system lists no DNS server."), condition: .attention, symbol: "character.book.closed"))
        } else {
            out.append(NetworkStage(id: .dns, title: L("DNS"), value: servers.count == 1 ? L("1 server") : L("%@ servers", String(servers.count)), caption: redactor.text(servers[0]),
                                    condition: .normal, symbol: "character.book.closed"))
        }

        out.append(NetworkStage(id: .internet, title: L("Internet"), value: connected ? L("Not checked") : "—",
                                caption: connected ? L("Quality checks are off") : "",
                                condition: connected ? .notChecked : (summary.status == .disconnected ? .absent : .waiting), symbol: "globe"))
        return out
    }
}

extension NetworkFact {
    /// Speed as "↓ 1.2 MB/s  ↑ 80 KB/s".
    public static func speeds(_ t: ThroughputSample) -> String {
        L("↓ %@  ↑ %@", NXFormat.rate(t.bytesInPerSecond), NXFormat.rate(t.bytesOutPerSecond))
    }

    /// The three traffic figures, each with what it does and does not include.
    static func trafficFacts(_ s: NetworkSnapshot) -> [NetworkFact] {
        let at = s.traffic.observedAt
        guard let t = s.traffic.value.value else {
            return [NetworkFact("trafficLink", L("Traffic on this connection"), s.traffic.value.unavailableReason?.title ?? "—", source: .interfaceCounters, at: at)]
        }
        var out = [NetworkFact("trafficLink", L("Traffic on this connection"), t.link.map(speeds) ?? L("Not connected"), source: .interfaceCounters, at: at,
                               note: t.linkName.map { L("Byte counters of %@, the physical interface carrying the connection. Local network traffic is included; tunnelled data counts once, in its encrypted form.", $0) })]
        if let tunnels = t.tunnels {
            out.append(NetworkFact("trafficTunnels", L("Inside tunnel interfaces"), speeds(tunnels), source: .interfaceCounters, at: at,
                                   note: L("The same data also crosses the connection above, so the two figures must not be added.")))
        }
        out.append(NetworkFact("trafficAll", L("All interfaces added up"), speeds(t.allInterfaces), source: .interfaceCounters, at: at,
                               note: L("Includes virtual interfaces, so data passing through a tunnel or bridge is counted more than once. Shows interface activity, not data transferred.")))
        return out
    }
}

/// One line in the inspector: a value, where it came from and when.
public struct NetworkFact: Sendable, Equatable, Identifiable {
    public var id: String
    public var label: String
    public var value: String
    public var source: ObservationSource?
    public var observedAt: Date?
    public var note: String?

    init(_ id: String, _ label: String, _ value: String, source: ObservationSource? = nil, at: Date? = nil, note: String? = nil) {
        self.id = id
        self.label = label
        self.value = value
        self.source = source
        observedAt = at
        self.note = note
    }

    public static func facts(for stage: NetworkStage.ID, in s: NetworkSnapshot, redactor r: NetworkRedactor) -> [NetworkFact] {
        let path = s.path.value.value
        let config = s.configuration.value.value
        func unavailable<T>(_ o: Observed<T>) -> String { o.value.unavailableReason?.title ?? "—" }
        switch stage {
        case .device:
            var out = [
                NetworkFact("state", L("State"), s.isAsleep ? L("Asleep") : L("Awake"), source: .power, at: s.lastWake,
                            note: s.lastWake.map { _ in L("Time shown is the last wake.") }),
                NetworkFact("primary", L("Default route interface"), s.primaryInterface.map { "\($0.name) · \($0.kind.title)" } ?? L("None"),
                            source: .systemConfiguration, at: s.configuration.observedAt),
                NetworkFact("interfaces", L("Usable interfaces"), path.map { $0.interfaces.map(\.name).joined(separator: ", ") } ?? unavailable(s.path),
                            source: .pathMonitor, at: s.path.observedAt),
            ]
            let tunnels = s.tunnels.value.value
            out.append(NetworkFact("tunnels", L("Tunnel interfaces"),
                                   tunnels.map { L("%@ present, %@ with routable addresses", String($0.count), String($0.filter(\.isActive).count)) } ?? unavailable(s.tunnels),
                                   source: .interfaceList, at: s.tunnels.observedAt,
                                   note: L("Recognised by interface name. NEXUS does not identify the software behind a tunnel or what it carries.")))
            out.append(NetworkFact("tunnelRoute", L("Default route via tunnel"), s.isDefaultRouteViaTunnel ? L("Yes") : L("No"),
                                   source: .systemConfiguration, at: s.configuration.observedAt))
            out += trafficFacts(s)
            return out

        case .link:
            var out: [NetworkFact] = []
            if let path {
                out.append(NetworkFact("status", L("Path status"), path.connectivity == .satisfied ? L("Usable") : L("Not usable"),
                                       source: .pathMonitor, at: s.path.observedAt,
                                       note: L("Reported by the system. It means a route exists, not that any server answers.")))
                out.append(NetworkFact("metered", L("Metered / Low Data Mode"),
                                       "\(path.isExpensive ? L("Yes") : L("No")) / \(path.isConstrained ? L("Yes") : L("No"))",
                                       source: .pathMonitor, at: s.path.observedAt))
            }
            switch s.wifi.value {
            case .value(let w):
                out.append(NetworkFact("wifiState", L("Wi-Fi"), !w.isPoweredOn ? L("Off") : (w.isAssociated ? L("Connected") : L("On, not connected")),
                                       source: .wireless, at: s.wifi.observedAt))
                if w.isAssociated {
                    if let rssi = w.rssi {
                        out.append(NetworkFact("rssi", L("Signal"), "\(rssi) dBm · \(SignalLevel(rssi: rssi).title)", source: .wireless, at: s.wifi.observedAt, note: SignalLevel.scale))
                    }
                    if let noise = w.noise { out.append(NetworkFact("noise", L("Noise"), "\(noise) dBm", source: .wireless, at: s.wifi.observedAt)) }
                    if let snr = w.snr { out.append(NetworkFact("snr", L("Signal-to-noise"), "\(snr) dB", source: .wireless, at: s.wifi.observedAt)) }
                    if let rate = w.transmitRate { out.append(NetworkFact("rate", L("Transmit rate"), "\(Int(rate)) Mbps", source: .wireless, at: s.wifi.observedAt)) }
                    if let ch = w.channel {
                        let parts = [L("Channel %@", String(ch.number)), ch.band?.title, ch.widthMHz.map { "\($0) MHz" }].compactMap { $0 }
                        out.append(NetworkFact("channel", L("Channel"), parts.joined(separator: " · "), source: .wireless, at: s.wifi.observedAt))
                    }
                    if let std = w.standard { out.append(NetworkFact("standard", L("Standard"), std.title, source: .wireless, at: s.wifi.observedAt)) }
                    if let sec = w.security { out.append(NetworkFact("security", L("Security"), sec.title, source: .wireless, at: s.wifi.observedAt)) }
                    out.append(NetworkFact("ssid", L("Network name"), L("Not read"), source: .wireless,
                                           note: L("macOS requires Location permission to read it. NEXUS does not ask for that permission.")))
                }
            case .unavailable(let reason):
                out.append(NetworkFact("wifiState", L("Wi-Fi"), reason == .notPresent ? L("No Wi-Fi hardware") : reason.title, source: .wireless, at: s.wifi.observedAt))
            }
            return out

        case .router:
            var out: [NetworkFact] = []
            out.append(NetworkFact("router4", L("IPv4 router"), config?.routerV4.map(r.text) ?? L("None"), source: .systemConfiguration, at: s.configuration.observedAt))
            out.append(NetworkFact("router6", L("IPv6 router"), config?.routerV6.map(r.text) ?? L("None"), source: .systemConfiguration, at: s.configuration.observedAt))
            let hw: String = switch s.gatewayHardware.value {
            case .value(let h): r.text(h) + (h.isLocallyAdministered ? " · " + L("locally administered") : "")
            case .unavailable(let reason): reason == .awaitingSample ? L("Not in the neighbour table yet") : reason.title
            }
            out.append(NetworkFact("hardware", L("Router hardware address"), hw, source: .neighborTable, at: s.gatewayHardware.observedAt,
                                   note: L("Read from the system's neighbour table. NEXUS sends nothing to the router.")))
            for (i, a) in (config?.addressesV4 ?? []).enumerated() {
                out.append(NetworkFact("v4-\(i)", L("This Mac (IPv4)"), r.text(a.address) + (a.prefixLength.map { " /\($0)" } ?? ""),
                                       source: .systemConfiguration, at: s.configuration.observedAt))
            }
            for (i, p) in (config?.prefixesV6 ?? []).enumerated() {
                out.append(NetworkFact("v6p-\(i)", L("IPv6 prefix"), r.text(p), source: .systemConfiguration, at: s.configuration.observedAt))
            }
            if let v6 = config?.addressesV6.filter({ $0.address.scope != .linkLocal }), !v6.isEmpty {
                let temporary = v6.filter(\.isTemporary).count
                out.append(NetworkFact("v6count", L("IPv6 addresses"), L("%@ (%@ temporary)", String(v6.count), String(temporary)),
                                       source: .systemConfiguration, at: s.configuration.observedAt,
                                       note: L("Temporary addresses are replaced regularly by the system; only prefix changes are recorded.")))
            }
            return out

        case .dns:
            let servers = config?.dnsServers ?? []
            if servers.isEmpty { return [NetworkFact("none", L("DNS servers"), L("None"), source: .systemConfiguration, at: s.configuration.observedAt)] }
            return servers.enumerated().map { i, a in
                NetworkFact("dns-\(i)", L("Server %@", String(i + 1)), r.text(a), source: .systemConfiguration, at: s.configuration.observedAt,
                            note: i == 0 ? L("The system's default resolvers. Some domains may use others (for example over a VPN).") : nil)
            }

        case .internet:
            return [
                NetworkFact("families", L("System reports"), path.map { p in
                    [p.supportsIPv4 ? "IPv4" : nil, p.supportsIPv6 ? "IPv6" : nil, p.supportsDNS ? "DNS" : nil].compactMap { $0 }.joined(separator: " · ")
                } ?? unavailable(s.path), source: .pathMonitor, at: s.path.observedAt),
            ]
        }
    }
}

// MARK: - Change text

extension NetworkChange.Kind {
    public var symbol: String {
        switch self {
        case .connected: "checkmark.circle"
        case .disconnected: "xmark.circle"
        case .primaryInterface: "arrow.left.arrow.right"
        case .router, .gatewayHardware: "wifi.router"
        case .ipv4Address, .ipv6Prefixes: "number"
        case .dnsServers: "character.book.closed"
        case .familySupport: "point.3.connected.trianglepath.dotted"
        case .metered: "gauge.with.dots.needle.33percent"
        case .lowDataMode: "tortoise"
        case .wifiPower, .wifiAssociation: "wifi"
        case .wifiChannel: "dot.radiowaves.left.and.right"
        case .tunnelRoute, .activeTunnels: "lock.shield"
        case .sleep: "moon.zzz"
        case .wake: "sun.max"
        case .readyAfterWake: "timer"
        }
    }

    public func title(_ r: NetworkRedactor) -> String {
        func iface(_ i: NetworkInterfaceRef?) -> String { i.map { "\($0.kind.title) (\($0.name))" } ?? L("none") }
        func list(_ a: [NetworkAddress]) -> String { a.isEmpty ? L("none") : a.map(r.text).joined(separator: ", ") }
        switch self {
        case .connected(let via): return via.map { L("Connected via %@", $0.kind.title) } ?? L("Connected")
        case .disconnected: return L("Disconnected")
        case .primaryInterface(let from, let to):
            if from == nil { return L("Default route now on %@", iface(to)) }
            if to == nil { return L("No default route") }
            return L("Switched from %@ to %@", iface(from), iface(to))
        case .router(let family, let from, let to):
            if to == nil { return L("%@ router removed", family.title) }
            if from == nil { return L("%@ router appeared", family.title) }
            return L("%@ router changed", family.title)
        case .gatewayHardware: return L("Router device changed (same address)")
        case .ipv4Address(let from, let to): return from.isEmpty ? L("IPv4 address assigned") : (to.isEmpty ? L("IPv4 address removed") : L("IPv4 address changed"))
        case .ipv6Prefixes(let from, let to): return from.isEmpty ? L("IPv6 prefix assigned") : (to.isEmpty ? L("IPv6 prefix removed") : L("IPv6 prefix changed"))
        case .dnsServers: return L("DNS servers changed")
        case .familySupport(let family, let available): return available ? L("%@ became available", family.title) : L("%@ no longer available", family.title)
        case .metered(let on): return on ? L("Network is metered") : L("Network is no longer metered")
        case .lowDataMode(let on): return on ? L("Low Data Mode on") : L("Low Data Mode off")
        case .wifiPower(let on): return on ? L("Wi-Fi turned on") : L("Wi-Fi turned off")
        case .wifiAssociation(let joined): return joined ? L("Wi-Fi joined a network") : L("Wi-Fi left the network")
        case .wifiChannel(let from, let to):
            return L("Wi-Fi channel %@ → %@", from.map { String($0.number) } ?? "—", to.map { String($0.number) } ?? "—")
        case .tunnelRoute(let via): return via ? L("Default route now via a tunnel interface") : L("Default route no longer via a tunnel interface")
        case .activeTunnels(let from, let to): return L("Active tunnel interfaces %@ → %@", String(from), String(to))
        case .sleep: return L("Mac went to sleep")
        case .wake: return L("Mac woke up")
        case .readyAfterWake(let seconds): return L("Network ready %@ after wake", NXFormat.seconds(seconds))
        }
    }

    /// The before and after values, when there are any.
    public func detail(_ r: NetworkRedactor) -> String? {
        func list(_ a: [NetworkAddress]) -> String { a.isEmpty ? L("none") : a.map(r.text).joined(separator: ", ") }
        func prefixes(_ a: [NetworkPrefix]) -> String { a.isEmpty ? L("none") : a.map(r.text).joined(separator: ", ") }
        switch self {
        case .router(_, let from, let to): return "\(from.map(r.text) ?? L("none")) → \(to.map(r.text) ?? L("none"))"
        case .gatewayHardware(let from, let to): return "\(r.text(from)) → \(r.text(to))"
        case .ipv4Address(let from, let to): return "\(list(from)) → \(list(to))"
        case .ipv6Prefixes(let from, let to): return "\(prefixes(from)) → \(prefixes(to))"
        case .dnsServers(let from, let to): return "\(list(from)) → \(list(to))"
        case .disconnected(let reason): return reason?.title
        case .wifiChannel(let from, let to):
            let a = from?.band?.title, b = to?.band?.title
            return a != b ? "\(a ?? "—") → \(b ?? "—")" : a
        default: return nil
        }
    }
}

extension NetworkChange {
    /// Sleep periods clipped to `domain`; a sleep with no wake yet runs to the end of it. Changes
    /// recorded after the end of the domain (the screen's clock can lag the data by a few
    /// seconds) are left out, so no range is ever empty or inverted.
    public static func sleepSpans(_ changes: [NetworkChange], in domain: ClosedRange<Date>) -> [ClosedRange<Date>] {
        var spans: [(start: Date, end: Date)] = []
        var start: Date?
        for c in changes {
            if c.kind == .sleep { start = c.at }
            if c.kind == .wake, let s = start {
                spans.append((s, c.at))
                start = nil
            }
        }
        if let start { spans.append((start, domain.upperBound)) }
        return spans.compactMap { span in
            let lower = max(span.start, domain.lowerBound), upper = min(span.end, domain.upperBound)
            return lower < upper ? lower...upper : nil
        }
    }

    public func title(_ r: NetworkRedactor) -> String { kind.title(r) }

    public func detail(_ r: NetworkRedactor) -> String? {
        var parts = [kind.detail(r)].compactMap { $0 }
        if let outage { parts.append(L("Offline for %@", NXFormat.seconds(outage))) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

extension NetworkChangeGroup {
    public func title(_ r: NetworkRedactor) -> String { headline.title(r) }

    public var extraCount: Int { changes.count - 1 }

    /// Directly measured timings in this group (outage length, time to network after wake).
    public var timing: String? {
        var parts: [String] = []
        for c in changes { if case .readyAfterWake(let s) = c.kind { parts.append(L("Network ready %@ after wake", NXFormat.seconds(s))) } }
        for c in changes { if let o = c.outage { parts.append(L("Offline for %@", NXFormat.seconds(o))) } }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

extension NXFormat {
    /// Short seconds: "0.8 s", "12 s", "3 min 4 s".
    public static func seconds(_ s: TimeInterval) -> String {
        if s < 10 { return L("%@ s", String(format: "%.1f", s)) }
        if s < 60 { return L("%@ s", String(Int(s.rounded()))) }
        return duration(s)
    }
}
