import SwiftUI
import Charts
import NexusCore

enum NetworkTab: String, CaseIterable, Identifiable {
    case topology = "Topology"
    case checks = "Checks"
    case timeline = "Timeline"
    var id: String { rawValue }
}

struct NetworkView: View {
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router
    @State private var tab: NetworkTab = .topology
    @State private var selection: TopologySelection?
    @State private var editingNode: TopologyNode?
    @State private var editingProbe: ProbeConfig?
    @State private var importError: String?

    private var store: NetworkStore { container.workspace.network }

    var body: some View {
        let s = store.summary
        Group {
            switch tab {
            case .topology:
                VStack(spacing: 0) {
                    statusStrip(s)
                    Divider()
                    TopologyEditor(selection: $selection, onEditNode: { editingNode = $0 },
                                   onAddCheck: { editingProbe = newProbe(scope: $0) }, onEditProbe: { editingProbe = $0 })
                }
            case .checks:
                ChecksTable(onEdit: { editingProbe = $0 }, onAdd: { editingProbe = newProbe(scope: .standalone) })
            case .timeline:
                NetworkTimeline()
            }
        }
        .navigationTitle(L("Network"))
        .navigationSubtitle(L("%@ online · %@/%@ checks passing · %@ verified links", s.nodesOnline, s.checksPassing, s.totalChecks, s.edgesVerified))
        .toolbar {
            ModeToolbarBadge()
            ToolbarItem(placement: .principal) {
                Picker(L("View"), selection: $tab) { ForEach(NetworkTab.allCases) { Text(L($0.rawValue)).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            ToolbarItemGroup(placement: .primaryAction) {
                if store.isSimulated { scenarioMenu }
                Button { store.setPaused(!store.isPaused) } label: {
                    Label(store.isPaused ? L("Resume Checks") : L("Pause Checks"), systemImage: store.isPaused ? "play.fill" : "pause.fill")
                }
                .help(store.isPaused ? L("Resume all checks") : L("Pause all checks"))
                Menu {
                    Button(L("Node…")) { editingNode = newNode() }
                    Button(L("Check…")) { editingProbe = newProbe(scope: .standalone) }
                    Divider()
                    Button(L("Import Topology…")) { importTopology() }
                    Button(L("Export Topology…")) { exportTopology() }
                } label: { Label(L("Add"), systemImage: "plus") }
                .help(L("Add a node or check"))
            }
        }
        .sheet(item: $editingNode) { n in NodeEditor(node: n, isNew: store.topology.node(n.id) == nil) }
        .sheet(item: $editingProbe) { p in ProbeEditor(probe: p, isNew: !store.probes.contains { $0.id == p.id }) }
        .alert(L("Import failed"), isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
            Button(L("OK")) {}
        } message: { Text(importError ?? "") }
        .onChange(of: router.newItemRequest) { editingNode = newNode() }
        .onAppear { if router.selectedNode != nil { tab = .topology } }
    }

    private var scenarioMenu: some View {
        Menu {
            ForEach(NetworkScenario.allCases) { sc in
                Button {
                    store.setScenario(sc)
                    container.settingsStore.update { $0.networkScenario = sc }
                } label: {
                    if sc == store.scenario { Label(sc.title, systemImage: "checkmark") } else { Text(sc.title) }
                }
            }
        } label: {
            Label(L("Scenario: %@", store.scenario.title), systemImage: "theatermasks")
        }
        .help(L("Simulation scenario (fault injection for the mock probe provider)"))
    }

    private func statusStrip(_ s: NetworkSummary) -> some View {
        HStack(spacing: NX.Space.l) {
            chip(.good, L("%@ online", s.nodesOnline))
            chip(.critical, L("%@ unreachable", s.nodesUnreachable))
            chip(.neutral, L("%@ unknown", s.nodesUnknown))
            Divider().frame(height: 14)
            chip(s.checksDown > 0 ? .critical : .good, L("%@/%@ checks passing", s.checksPassing, s.totalChecks))
            chip(.good, L("%@ verified links", s.edgesVerified), symbol: "checkmark.seal.fill")
            chip(.neutral, L("%@ unverified", s.edgesUnverified), symbol: "seal")
            if store.isPaused { StatusPill(tone: .paused, text: L("All checks paused"), compact: true) }
            Spacer()
            if store.isSimulated {
                Text(L("Mock probes · no packets leave this Mac")).font(NX.Font.caption).foregroundStyle(NX.simulated)
            }
        }
        .padding(.horizontal, NX.Space.l)
        .padding(.vertical, 8)
        .background(NX.surface)
    }

    private func chip(_ tone: Tone, _ text: String, symbol: String? = nil) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol ?? tone.symbol).font(.system(size: 10, weight: .bold)).foregroundStyle(tone.color)
            Text(text).font(NX.Font.caption).foregroundStyle(NX.textSecondary).monospacedDigit()
        }
    }

    private func newNode() -> TopologyNode {
        let n = store.topology.nodes.count
        let letter = n < 26 ? String(UnicodeScalar(UInt8(65 + n))) : "\(n + 1)"
        let maxX = store.topology.nodes.map(\.position.x).max() ?? 0
        return TopologyNode(name: L("Node %@", letter), kind: .remoteHost, tint: NodeTint.allCases[n % 8], position: TopologyPoint(x: maxX + 240, y: 0))
    }

    private func newProbe(scope: ProbeScope) -> ProbeConfig {
        let role: ProbeRole
        switch scope {
        case .path: role = .endToEnd
        default: role = .reachability
        }
        return ProbeConfig(name: "", kind: role == .endToEnd ? .http : .tcp, role: role, scope: scope, target: ProbeTarget(), interval: 60, timeout: 5, enabled: false)
    }

    private func importTopology() {
        guard let url = FilePanels.chooseFile(title: L("Import topology JSON"), allowedExtensions: ["json"]) else { return }
        do {
            let data = try Data(contentsOf: url)
            guard data.count < 5_000_000 else { throw ValidationError.outOfRange("File size") }
            try store.importTopology(data)
        } catch {
            importError = (error as? LocalizedError)?.errorDescription ?? L("The file is not a valid NEXUS topology.")
        }
    }

    private func exportTopology() {
        guard let data = try? store.exportTopology() else { return }
        _ = FilePanels.save(data: data, suggestedName: "nexus-topology.json")
    }
}

// MARK: - Checks

struct ChecksTable: View {
    var onEdit: (ProbeConfig) -> Void
    var onAdd: () -> Void
    @Environment(AppContainer.self) private var container
    @State private var selected: UUID?

    private var store: NetworkStore { container.workspace.network }

    var body: some View {
        VStack(spacing: 0) {
            if store.probes.isEmpty {
                EmptyStateView(symbol: "waveform.path.ecg", title: L("No checks configured"),
                               message: L("Checks are defined entirely by you: target, protocol, interval and expectations. New checks start disabled.")) {
                    Button(L("Add Check…"), action: onAdd).buttonStyle(.borderedProminent)
                }
                .frame(maxHeight: .infinity)
            } else {
                Table(store.probes, selection: $selected) {
                    TableColumn(L("Status")) { p in StatusPill(tone: store.health(p).tone, text: store.health(p).title, compact: true) }.width(min: 80, ideal: 90)
                    TableColumn(L("Check")) { p in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(p.name).font(NX.Font.bodyMedium)
                            Text("\(p.role.title) · \(store.scopeDescription(p.scope))").font(NX.Font.caption).foregroundStyle(NX.textSecondary)
                        }
                    }.width(min: 180, ideal: 240)
                    TableColumn(L("Method")) { p in
                        Label("\(p.kind.title)\(p.ipFamily == .any ? "" : " · \(p.ipFamily.title)")", systemImage: p.kind.symbol).font(NX.Font.callout)
                    }.width(min: 100, ideal: 130)
                    TableColumn(L("Target")) { p in Text(p.target.display).font(NX.Font.monoSmall).foregroundStyle(NX.textSecondary).lineLimit(1) }.width(min: 120, ideal: 200)
                    TableColumn(L("Latency")) { p in
                        HStack(spacing: 6) {
                            Sparkline(points: store.latencyPoints(p).suffix(40).map { $0 }, color: NX.series(0), height: 18, fill: false).frame(width: 60)
                            Text(NXFormat.milliseconds(store.results[p.id]?.last?.latencyMs)).font(NX.Font.caption).monospacedDigit()
                        }
                    }.width(min: 110, ideal: 130)
                    TableColumn(L("Success")) { p in Text(store.successRate(p).map { NXFormat.percent($0, digits: 1) } ?? "—").monospacedDigit() }.width(60)
                    TableColumn(L("Fails")) { p in Text("\(NetworkStatusEvaluator.consecutiveFailures(store.results[p.id] ?? []))").monospacedDigit() }.width(40)
                    TableColumn(L("Every")) { p in Text(NXFormat.duration(p.interval)).foregroundStyle(NX.textSecondary) }.width(50)
                    TableColumn(L("On")) { p in
                        Toggle("", isOn: Binding(get: { p.enabled }, set: { store.setProbeEnabled(p.id, $0) })).labelsHidden().toggleStyle(.switch).controlSize(.mini)
                    }.width(40)
                }
                .contextMenu(forSelectionType: UUID.self) { ids in
                    if let id = ids.first, let p = store.probes.first(where: { $0.id == id }) {
                        Button(L("Run Now")) { store.runNow(id) }
                        Button(L("Edit…")) { onEdit(p) }
                        Button(p.enabled ? L("Disable") : L("Enable")) { store.setProbeEnabled(id, !p.enabled) }
                        Divider()
                        Button(L("Delete"), role: .destructive) { store.deleteProbe(id) }
                    }
                } primaryAction: { ids in
                    if let id = ids.first, let p = store.probes.first(where: { $0.id == id }) { onEdit(p) }
                }
                if let id = selected, let p = store.probes.first(where: { $0.id == id }) {
                    Divider()
                    ProbeDetail(probe: p, onEdit: { onEdit(p) })
                        .frame(height: 300)
                }
            }
        }
    }
}

struct ProbeDetail: View {
    var probe: ProbeConfig
    var onEdit: () -> Void
    @Environment(AppContainer.self) private var container

    var body: some View {
        let store = container.workspace.network
        let results = Array((store.results[probe.id] ?? []).reversed().prefix(40))
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: NX.Space.m) {
                HStack {
                    Text(probe.name).font(NX.Font.sectionTitle)
                    StatusPill(tone: store.health(probe).tone, text: store.health(probe).title)
                    Spacer()
                    Button(L("Run Now")) { store.runNow(probe.id) }.disabled(store.inFlight.contains(probe.id))
                    Button(L("Edit…"), action: onEdit)
                }
                if probe.role == .endToEnd {
                    let path = store.pathStatus(probe)
                    HStack(spacing: NX.Space.m) {
                        SemanticStatusRow(label: L("End-to-end"), tone: path.endToEnd.tone, title: path.endToEnd.title, detail: path.endToEnd.detail())
                        SemanticStatusRow(label: L("Path"), tone: path.verification.tone, title: path.verification.title, detail: path.verification.detail(), symbol: path.verification.symbol)
                    }
                }
                TimeSeriesChart(series: [ChartSeries(id: "lat", name: L("Latency"), color: NX.series(0), points: store.latencyPoints(probe))], style: .milliseconds, height: 120)
                if !probe.expectations.isEmpty {
                    HStack(spacing: 6) {
                        Text(L("Expectations:")).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
                        ForEach(probe.expectations, id: \.self) { TagChip(text: $0.summary) }
                    }
                }
            }
            .padding(NX.Space.l)
            .frame(maxWidth: .infinity)
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                Text(L("RESULTS")).font(NX.Font.micro).tracking(0.5).foregroundStyle(NX.textTertiary).padding(NX.Space.m)
                List(results) { r in ResultRow(result: r) }
                    .listStyle(.plain)
            }
            .frame(width: 380)
        }
        .background(NX.surface)
    }
}

struct ResultRow: View {
    var result: ProbeResult

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: result.outcome.isSuccess ? "checkmark.circle.fill" : (result.outcome == .timeout ? "clock.badge.xmark" : "xmark.circle.fill"))
                .foregroundStyle(result.outcome.isSuccess ? NX.good : NX.critical)
                .font(.system(size: 11))
            VStack(alignment: .leading, spacing: 1) {
                HStack {
                    Text(result.timestamp, format: .nxDateTime.hour().minute().second()).font(NX.Font.caption).monospacedDigit()
                    Text(result.outcome.rawValue.capitalized).font(NX.Font.captionMedium)
                    if let ms = result.latencyMs { Text(NXFormat.milliseconds(ms)).font(NX.Font.caption).foregroundStyle(NX.textSecondary) }
                    if let code = result.statusCode { Text(L("HTTP %@", code)).font(NX.Font.caption).foregroundStyle(NX.textSecondary) }
                }
                Text("\(result.method) · \(result.scopeDescription)").font(.system(size: 10)).foregroundStyle(NX.textTertiary).lineLimit(1)
                if let e = result.errorMessage { Text(e).font(.system(size: 10)).foregroundStyle(NX.critical).lineLimit(2) }
                if !result.failedExpectations.isEmpty { Text(result.failedExpectations.joined(separator: " · ")).font(.system(size: 10)).foregroundStyle(NX.warning).lineLimit(2) }
                if result.baselineChecked {
                    Text(L("Baseline: %@ · observed “%@”", result.baselineMatched == true ? "matched" : result.baselineMatched == false ? L("mismatch") : L("no evidence"), result.observedValue ?? "—"))
                        .font(.system(size: 10)).foregroundStyle(NX.textTertiary).lineLimit(1)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Timeline

struct NetworkTimeline: View {
    @Environment(AppContainer.self) private var container
    @State private var range: TimeRange = .fifteenMinutes
    @State private var chosen: Set<UUID> = []
    @State private var history: [UUID: [MetricPoint]] = [:]

    private var store: NetworkStore { container.workspace.network }

    private var shownProbes: [ProbeConfig] {
        let base = chosen.isEmpty ? Array(store.probes.filter(\.enabled).prefix(4)) : store.probes.filter { chosen.contains($0.id) }
        return Array(base.prefix(6))
    }

    var body: some View {
        Page {
            Card {
                VStack(alignment: .leading, spacing: NX.Space.m) {
                    CardHeader(L("Latency"), symbol: "waveform.path.ecg", subtitle: L("Choose up to six checks")) {
                        Menu(L("Checks")) {
                            ForEach(store.probes) { p in
                                Button {
                                    if chosen.contains(p.id) { chosen.remove(p.id) } else if chosen.count < 6 { chosen.insert(p.id) }
                                } label: {
                                    if shownProbes.contains(where: { $0.id == p.id }) { Label(p.name, systemImage: "checkmark") } else { Text(p.name) }
                                }
                            }
                        }
                        .fixedSize()
                        RangePicker(range: $range, options: [.fifteenMinutes, .oneHour, .sixHours, .oneDay, .sevenDays])
                    }
                    let now = Date()
                    TimeSeriesChart(series: shownProbes.enumerated().map { i, p in
                        ChartSeries(id: p.id.uuidString, name: p.name, color: NX.series(store.probes.firstIndex(where: { $0.id == p.id }) ?? i),
                                    points: range.isLive ? store.latencyPoints(p).filter { $0.date >= now.addingTimeInterval(-range.duration) } : (history[p.id] ?? []))
                    }, style: .milliseconds, xDomain: now.addingTimeInterval(-range.duration)...now, height: 220)
                }
            }
            .task(id: "\(range.rawValue)-\(shownProbes.map(\.id))") { await load() }

            Card {
                VStack(alignment: .leading, spacing: NX.Space.s) {
                    CardHeader(L("Incident timeline"), symbol: "clock.badge.exclamationmark", subtitle: L("Failures, timeouts and baseline changes, newest first"))
                    let failures = store.recentResults(limit: 80, failuresOnly: true)
                    let events = container.workspace.events.events.filter { $0.category == .networkCheck || $0.category == .baselineChange }.prefix(30)
                    if failures.isEmpty && events.isEmpty {
                        Text(L("No incidents recorded.")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
                    }
                    ForEach(Array(events)) { e in EventRow(event: e) }
                    if !failures.isEmpty {
                        Divider()
                        Text(L("Failed results")).font(NX.Font.captionMedium).foregroundStyle(NX.textSecondary)
                        ForEach(failures.prefix(30)) { r in
                            HStack(alignment: .top) {
                                Text(store.probes.first { $0.id == r.probeID }?.name ?? L("Deleted check")).font(NX.Font.callout).frame(width: 200, alignment: .leading).lineLimit(1)
                                ResultRow(result: r)
                            }
                        }
                    }
                }
            }
        }
    }

    private func load() async {
        guard !range.isLive else { return }
        var map: [UUID: [MetricPoint]] = [:]
        for p in shownProbes { map[p.id] = await store.latencyHistory(p, range: range) }
        history = map
    }
}
