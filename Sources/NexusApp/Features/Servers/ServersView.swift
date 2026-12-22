import SwiftUI
import NexusCore

struct ServersView: View {
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router
    @State private var editing: ServerConfig?
    @State private var confirmDelete: ServerConfig?

    private var store: ServerStore { container.workspace.servers }

    var body: some View {
        @Bindable var router = router
        let selected = store.server(router.selectedServer) ?? store.servers.first
        GeometryReader { geo in HStack(spacing: 0) {
            let compact = geo.size.width < 860
            list(selected: selected?.id)
                .frame(width: compact ? 232 : 290)
            Divider()
            Group {
                if let s = selected {
                    ServerDetail(server: s, compact: compact, onEdit: { editing = s })
                        .id(s.id)
                } else {
                    EmptyStateView(symbol: "server.rack", title: L("No servers yet"),
                                   message: L("Add a Linux server to monitor CPU, memory, disk and NVIDIA GPUs over SSH. Monitoring stays off until you enable it.")) {
                        Button(L("Add Server…")) { editing = newServer() }.buttonStyle(.borderedProminent)
                    }
                    .frame(maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(NX.canvas)
        } }
        .navigationTitle(L("Servers"))
        .navigationSubtitle(L("%@ of %@ monitored online", store.onlineCount, store.monitored.count))
        .toolbar {
            ModeToolbarBadge()
            ToolbarItem(placement: .primaryAction) {
                Button { editing = newServer() } label: { Label(L("Add Server"), systemImage: "plus") }.help(L("Add server (⌘N)"))
            }
        }
        .sheet(item: $editing) { s in ServerEditor(server: s, isNew: store.server(s.id) == nil) }
        .confirmationDialog(L("Delete %@?", confirmDelete?.name ?? "server"), isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button(L("Delete"), role: .destructive) {
                if let s = confirmDelete { store.delete(s.id); if router.selectedServer == s.id { router.selectedServer = nil } }
            }
        } message: {
            Text(L("Its configuration and collected history are removed from NEXUS. Nothing on the server is changed."))
        }
        .onChange(of: router.newItemRequest) { editing = newServer() }
    }

    private func newServer() -> ServerConfig {
        ServerConfig(name: "", host: "", username: "", pollInterval: container.mode == .simulation ? 10 : 30, monitoringEnabled: false)
    }

    private func list(selected: UUID?) -> some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                ForEach(store.servers) { s in
                    ServerListItem(server: s, runtime: store.runtime[s.id] ?? ServerRuntime(), selected: s.id == selected)
                        .contentShape(Rectangle())
                        .onTapGesture { router.selectedServer = s.id }
                        .accessibilityAction { router.selectedServer = s.id }
                        .contextMenu {
                            Button(L("Refresh Now")) { store.refreshNow(s.id) }.disabled(!s.monitoringEnabled)
                            Button(s.monitoringEnabled ? L("Pause Monitoring") : L("Start Monitoring")) { store.setMonitoring(s.id, enabled: !s.monitoringEnabled) }
                            Button(L("Edit…")) { editing = s }
                            Divider()
                            Button(L("Delete…"), role: .destructive) { confirmDelete = s }
                        }
                }
            }
            .padding(10)
        }
        .background(NX.canvas)
    }
}

struct ServerListItem: View {
    var server: ServerConfig
    var runtime: ServerRuntime
    var selected: Bool

    var body: some View {
        let snap = runtime.state.isOnline ? runtime.latest : nil
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(server.name).font(NX.Font.bodyMedium).lineLimit(1)
                    if let alias = server.sshAlias {
                        Text("Host \(alias)").font(NX.Font.monoSmall).foregroundStyle(NX.textTertiary).lineLimit(1)
                    }
                }
                Spacer()
                ServerStateBadge(state: runtime.state, compact: true)
            }
            HStack(spacing: 10) {
                labeledMeter(L("CPU"), snap?.cpuUsage, Tone.load(snap?.cpuUsage, warn: 0.9))
                labeledMeter(L("MEM"), snap?.memoryFraction, Tone.load(snap?.memoryFraction, warn: 0.9))
                if let gpus = snap?.gpus, !gpus.isEmpty {
                    labeledMeter(L("GPU"), gpus.compactMap(\.utilization).isEmpty ? nil : snap?.averageGPUUtilization.map { $0 / 100 }, NX.data)
                }
            }
            if !server.tags.isEmpty {
                HStack(spacing: 4) { ForEach(server.tags.prefix(3), id: \.self) { TagChip(text: $0) } }
            }
        }
        .padding(10)
        .hoverHighlight(selected: selected)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }

    private func labeledMeter(_ label: String, _ v: Double?, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 3) {
                Text(label).font(NX.Font.micro).foregroundStyle(NX.textTertiary)
                Spacer(minLength: 0)
                Text(v.map { NXFormat.percent($0) } ?? "—").font(NX.Font.caption).monospacedDigit()
            }
            .lineLimit(1)
            MeterBar(fraction: v, color: color, height: 3)
        }
    }
}

struct ServerDetail: View {
    var server: ServerConfig
    var compact = false
    var onEdit: () -> Void
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router
    @State private var range: TimeRange = .fifteenMinutes
    @State private var history: [String: [MetricPoint]] = [:]
    @State private var showQuery = false

    private var store: ServerStore { container.workspace.servers }

    var body: some View {
        let rt = store.runtime[server.id] ?? ServerRuntime()
        let snap = rt.latest
        Page {
            header(rt)
            stateNotice(rt)
            if let snap {
                systemCards(snap, stale: !rt.state.isOnline)
                chartsSection(snap)
                gpuSection(snap, stale: !rt.state.isOnline)
            } else if server.monitoringEnabled {
                LoadingRow(text: rt.state == .connecting ? L("Connecting…") : L("Waiting for the first sample…"))
            }
            transparency
        }
        .task(id: "\(range.rawValue)-\(server.id)") { await loadHistory() }
        .onChange(of: router.refreshRequest) { store.refreshNow(server.id) }
    }

    private func key(_ snap: ServerSnapshot?) -> [String] {
        var keys = [ServerSeries.cpu(server.id), ServerSeries.memory(server.id)]
        for g in snap?.gpus ?? [] { keys += [ServerSeries.gpuUtil(server.id, g.index), ServerSeries.gpuMemory(server.id, g.index)] }
        return keys
    }

    private func loadHistory() async {
        guard !range.isLive else { history = [:]; return }
        var map: [String: [MetricPoint]] = [:]
        for k in key(store.runtime[server.id]?.latest) { map[k] = await store.historyPoints(k, range: range) }
        history = map
    }

    private func points(_ k: String) -> [MetricPoint] {
        if range.isLive {
            let cutoff = Date().addingTimeInterval(-range.duration)
            return store.points(k).filter { $0.date >= cutoff }
        }
        return history[k] ?? []
    }

    // MARK: Header

    private func header(_ rt: ServerRuntime) -> some View {
        VStack(alignment: .leading, spacing: NX.Space.m) {
        HStack(alignment: .top, spacing: NX.Space.m) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(server.name).font(NX.Font.pageTitle).lineLimit(1)
                    ServerStateBadge(state: rt.state)
                    if store.isSimulated { SimulatedBadge() }
                }
                ViewThatFits(in: .horizontal) {
                    address(tags: true)
                    address(tags: false)
                }
                let timing = [
                    L("Last sample %@", NXFormat.relative(rt.lastSuccess)),
                    server.monitoringEnabled ? rt.nextAttempt.map { L("Next %@", NXFormat.relative($0)) } : nil,
                    rt.latest?.collectionLatency.map { L("Query %@", NXFormat.milliseconds($0 * 1_000)) },
                ].compactMap { $0 }
                ViewThatFits(in: .horizontal) {
                    Text(timing.joined(separator: " · "))
                    Text(timing.prefix(2).joined(separator: " · "))
                    Text(timing[0])
                }
                .font(NX.Font.caption).foregroundStyle(NX.textTertiary).lineLimit(1).monospacedDigit()
            }
            Spacer(minLength: NX.Space.m)
            Toggle(L("Monitor"), isOn: Binding(get: { server.monitoringEnabled }, set: { store.setMonitoring(server.id, enabled: $0) }))
                .toggleStyle(.switch).controlSize(.small).fixedSize()
                .help(L("Polling runs only while this is on"))
        }
        HStack(spacing: 8) {
            Button { store.refreshNow(server.id) } label: { Label(L("Refresh"), systemImage: "arrow.clockwise") }
                .disabled(!server.monitoringEnabled).help(L("Refresh now (⌘R)"))
            Button { onEdit() } label: { Label(L("Edit…"), systemImage: "pencil") }.help(L("Edit…"))
            Spacer(minLength: 0)
            RangePicker(range: $range, options: [.fiveMinutes, .fifteenMinutes, .oneHour, .sixHours, .oneDay, .sevenDays])
        }
        .labelStyle(CompactLabel(iconOnly: compact))
        .controlSize(.small)
        }
    }

    /// Where it is and how NEXUS signs in; the tags go first when room is short.
    private func address(tags: Bool) -> some View {
        HStack(spacing: 6) {
            Text("\(server.username)@\(server.host):\(server.port)").font(NX.Font.mono).foregroundStyle(NX.textSecondary)
                .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            Text("·").foregroundStyle(NX.textTertiary)
            Text(server.auth.title).font(NX.Font.callout).foregroundStyle(NX.textSecondary).lineLimit(1).fixedSize()
            if let alias = server.sshAlias {
                Button {
                    if let h = container.workspace.ssh.host(alias: alias) { router.selectedHost = h.id }
                    router.open(.ssh)
                } label: {
                    Label("Host \(alias)", systemImage: "terminal").font(NX.Font.callout).lineLimit(1).fixedSize()
                }
                .buttonStyle(.link)
                .help(L("ssh_config name of this server; opens it in SSH"))
            }
            if tags { ForEach(server.tags, id: \.self) { TagChip(text: $0) } }
        }
    }

    @ViewBuilder
    private func stateNotice(_ rt: ServerRuntime) -> some View {
        switch rt.state {
        case .notMonitored:
            Notice(tone: .paused, title: L("Monitoring is off"),
                   message: container.mode == .live
                   ? L("When enabled, NEXUS runs one fixed, read-only query over SSH every %@ s using your %@. No other commands are ever sent.", Int(server.pollInterval), server.auth.title)
                   : L("Enable monitoring to stream simulated metrics for this server."),
                   actionTitle: L("Start Monitoring")) { store.setMonitoring(server.id, enabled: true) }
        case .offline(let since, let error):
            Notice(tone: .critical, title: L("Offline since %@", NXFormat.relative(since)),
                   message: L("%@ Retrying with exponential backoff (%@ failures). Metrics below are the last known values.", error.resolved, rt.consecutiveFailures))
        case .retrying(let n, let error):
            Notice(tone: .warning, title: LP("Collection failed (%@ attempt)", "Collection failed (%@ attempts)", n), message: error.resolved)
        default:
            EmptyView()
        }
    }

    // MARK: System

    private func systemCards(_ snap: ServerSnapshot, stale: Bool) -> some View {
        CardColumns(minimum: 170) {
            Card(fillHeight: true) {
                VStack(alignment: .leading, spacing: NX.Space.s) {
                    CardHeader(L("CPU"), symbol: "cpu", subtitle: snap.cpuModel)
                    HStack(alignment: .firstTextBaseline) {
                        Text(NXFormat.percent(snap.cpuUsage)).font(NX.Font.metricL).lineLimit(1).minimumScaleFactor(0.6)
                        Text(L("%@ cores", snap.cpuCores.map(String.init) ?? "—")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
                    }
                    MeterBar(fraction: snap.cpuUsage, color: Tone.load(snap.cpuUsage, warn: 0.9))
                    if let l = snap.load {
                        Text(L("Load %@ · %@ · %@", NXFormat.number(l.one, digits: 2), NXFormat.number(l.five, digits: 2), NXFormat.number(l.fifteen, digits: 2)))
                            .font(NX.Font.caption).foregroundStyle(NX.textSecondary).monospacedDigit()
                    }
                }
            }
            Card(fillHeight: true) {
                VStack(alignment: .leading, spacing: NX.Space.s) {
                    CardHeader(L("Memory"), symbol: "memorychip")
                    HStack(alignment: .firstTextBaseline) {
                        Text(NXFormat.bytes(snap.memoryUsed)).font(NX.Font.metricL).lineLimit(1).minimumScaleFactor(0.6)
                        Text(L("of %@", NXFormat.bytes(snap.memoryTotal))).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
                    }
                    MeterBar(fraction: snap.memoryFraction, color: Tone.load(snap.memoryFraction, warn: 0.9))
                    Text(L("%@ in use", NXFormat.percent(snap.memoryFraction))).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
                }
            }
            Card(fillHeight: true) {
                VStack(alignment: .leading, spacing: NX.Space.s) {
                    CardHeader(L("Root disk"), symbol: "internaldrive")
                    HStack(alignment: .firstTextBaseline) {
                        Text(NXFormat.bytes(snap.diskUsed, style: .file)).font(NX.Font.metricL).lineLimit(1).minimumScaleFactor(0.6)
                        Text(L("of %@", NXFormat.bytes(snap.diskTotal, style: .file))).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
                    }
                    MeterBar(fraction: snap.diskFraction, color: Tone.load(snap.diskFraction, warn: 0.85))
                    Text(L("Up %@", NXFormat.duration(snap.uptime))).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
                }
            }
        }
        .opacity(stale ? 0.6 : 1)
    }

    // MARK: Charts

    private func chartsSection(_ snap: ServerSnapshot) -> some View {
        let now = Date()
        let domain = now.addingTimeInterval(-range.duration)...now
        return VStack(alignment: .leading, spacing: NX.Space.l) {
            Card {
                VStack(alignment: .leading, spacing: NX.Space.m) {
                    CardHeader(L("CPU & memory"), symbol: "chart.xyaxis.line")
                    TimeSeriesChart(series: [
                        ChartSeries(id: "cpu", name: L("CPU"), color: NX.data, points: points(ServerSeries.cpu(server.id))),
                        ChartSeries(id: "mem", name: L("Memory"), color: NX.dataSecond, points: points(ServerSeries.memory(server.id))),
                    ], style: .percent, yDomain: 0...100, xDomain: domain, height: 150)
                }
            }
            if !snap.gpus.isEmpty {
                CardColumns(minimum: 300) {
                    Card {
                        VStack(alignment: .leading, spacing: NX.Space.m) {
                            CardHeader(L("GPU utilisation"), symbol: "gauge.with.needle")
                            IntensityRows(rows: snap.gpus.map { g in
                                .init(id: "u\(g.index)", name: L("GPU %@", g.index), points: points(ServerSeries.gpuUtil(server.id, g.index)), latest: g.utilization)
                            }, domain: domain)
                        }
                    }
                    Card {
                        VStack(alignment: .leading, spacing: NX.Space.m) {
                            CardHeader(L("GPU memory"), symbol: "memorychip.fill")
                            IntensityRows(rows: snap.gpus.map { g in
                                .init(id: "m\(g.index)", name: L("GPU %@", g.index), points: points(ServerSeries.gpuMemory(server.id, g.index)), latest: g.memoryFraction.map { $0 * 100 })
                            }, domain: domain)
                        }
                    }
                }
            }
        }
    }

    // MARK: GPUs

    @ViewBuilder
    private func gpuSection(_ snap: ServerSnapshot, stale: Bool) -> some View {
        switch snap.gpuAvailability {
        case .disabled:
            Notice(tone: .paused, title: L("GPU collection is off for this server"), message: L("Turn it on in Edit… to query nvidia-smi."))
        case .notDetected:
            Card {
                HStack(spacing: 10) {
                    Image(systemName: "square.grid.3x3.slash").foregroundStyle(NX.textTertiary)
                    Text(L("No NVIDIA GPU detected (nvidia-smi not found or reported no devices).")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
                }
            }
        case .present:
            Card(padding: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    CardHeader(L("GPUs"), symbol: "square.grid.3x3.fill", subtitle: LP("%@ device · nvidia-smi", "%@ devices · nvidia-smi", snap.gpus.count)) {
                        if stale { StatusPill(tone: .critical, text: L("Last known"), compact: true) }
                    }
                    .padding(NX.Space.l)
                    Divider()
                    if !compact { gpuHeaderRow }
                    ForEach(snap.gpus) { g in
                        GPURow(gpu: g, server: server, compact: compact)
                        if g.index != snap.gpus.last?.index { Divider().padding(.leading, NX.Space.l) }
                    }
                }
            }
            .opacity(stale ? 0.65 : 1)
            processSection(snap)
        }
    }

    private var gpuHeaderRow: some View {
        HStack(spacing: NX.Space.m) {
            Text("#").frame(width: 22, alignment: .leading)
            Text(L("Device")).frame(width: 190, alignment: .leading)
            Text(L("Utilisation")).frame(maxWidth: .infinity, alignment: .leading)
            Text(L("Memory")).frame(maxWidth: .infinity, alignment: .leading)
            Text(L("Temp")).frame(width: 56, alignment: .trailing)
            Text(L("Power")).frame(width: 96, alignment: .trailing)
        }
        .font(NX.Font.micro).foregroundStyle(NX.textTertiary)
        .padding(.horizontal, NX.Space.l).padding(.vertical, 6)
        .background(NX.track.opacity(0.5))
    }

    @ViewBuilder
    private func processSection(_ snap: ServerSnapshot) -> some View {
        if let procs = snap.gpuProcesses {
            Card {
                VStack(alignment: .leading, spacing: NX.Space.s) {
                    CardHeader(L("GPU compute processes"), symbol: "list.bullet.rectangle", subtitle: L("Listed because you authorised process visibility for this server"))
                    if procs.isEmpty {
                        Text(L("No compute processes running.")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
                    } else {
                        Table(procs) {
                            TableColumn(L("GPU")) { p in Text(p.gpuIndex.map { "\($0)" } ?? "—").monospacedDigit() }.width(40)
                            TableColumn(L("PID")) { p in Text(verbatim: "\(p.pid)").monospacedDigit() }.width(70)
                            TableColumn(L("Process"), value: \.processName)
                            TableColumn(L("GPU memory")) { p in Text(p.usedMemoryMiB.map { NXFormat.bytes($0 * 1_048_576) } ?? "—").monospacedDigit() }.width(110)
                        }
                        .frame(height: min(240, CGFloat(procs.count) * 26 + 32))
                    }
                }
            }
        } else {
            Notice(tone: .info, title: L("GPU process listing not authorised"),
                   message: L("NEXUS shows per-process GPU usage only if you allow it for this server."),
                   actionTitle: L("Allow…")) { onEdit() }
        }
    }

    // MARK: Transparency

    private var transparency: some View {
        DisclosureGroup(isExpanded: $showQuery) {
            VStack(alignment: .leading, spacing: 6) {
                Text(L("This exact read-only script is the only thing NEXUS executes on the server (assembled from constants; no user input is interpolated):"))
                    .font(NX.Font.caption).foregroundStyle(NX.textSecondary)
                Text(RemoteQuery.script(includeGPU: server.collectGPU, includeProcesses: server.allowProcessList)
                    .replacingOccurrences(of: "; echo", with: ";\necho"))
                    .font(NX.Font.monoSmall)
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(NX.track.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
                Text(L("ssh runs with -F none (no ssh_config), BatchMode, an app-owned known_hosts file, and all forwarding disabled."))
                    .font(NX.Font.caption).foregroundStyle(NX.textTertiary)
            }
            .padding(.top, 6)
        } label: {
            Label(L("What NEXUS runs on this server"), systemImage: "lock.shield").font(NX.Font.callout)
        }
    }
}

/// Icon and title, or the icon alone where room is short; the title stays for VoiceOver.
private struct CompactLabel: LabelStyle {
    var iconOnly: Bool

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon
            if !iconOnly { configuration.title }
        }
        .accessibilityRepresentation { configuration.title }
    }
}

struct GPURow: View {
    var gpu: GPUStat
    var server: ServerConfig
    var compact = false

    var body: some View {
        Group {
            if compact {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: NX.Space.s) { index; device; Spacer(minLength: 4); temperature }
                    HStack(spacing: NX.Space.m) { utilisation; memory }
                }
            } else {
                HStack(spacing: NX.Space.m) {
                    index
                    device.frame(width: 190, alignment: .leading)
                    utilisation.frame(maxWidth: .infinity)
                    memory.frame(maxWidth: .infinity)
                    temperature.frame(width: 56, alignment: .trailing)
                    Text(L("%@ / %@ W", gpu.powerDrawW.map { "\(Int($0))" } ?? "—", gpu.powerLimitW.map { "\(Int($0))" } ?? "—"))
                        .font(NX.Font.caption).monospacedDigit().foregroundStyle(NX.textSecondary).frame(width: 96, alignment: .trailing)
                }
            }
        }
        .padding(.horizontal, NX.Space.l)
        .padding(.vertical, 9)
        .accessibilityElement(children: .combine)
    }

    private var index: some View {
        Text("\(gpu.index)").font(NX.Font.bodyMedium).monospacedDigit().frame(width: 22, alignment: .leading)
    }

    private var device: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(gpu.name).font(NX.Font.callout).lineLimit(1)
            if (gpu.utilization ?? 100) <= server.gpuIdleUtilizationThreshold { Text(L("Idle")).font(NX.Font.micro).foregroundStyle(NX.textTertiary) }
        }
    }

    private var utilisation: some View {
        HStack(spacing: 8) {
            MeterBar(fraction: gpu.utilization.map { $0 / 100 }, color: NX.data, height: 5)
            Text(gpu.utilization.map { NXFormat.percent($0 / 100) } ?? "—").font(NX.Font.captionMedium).monospacedDigit().frame(width: 36, alignment: .trailing)
        }
    }

    private var memory: some View {
        let full = (gpu.memoryFraction ?? 0) >= server.gpuMemoryAlertThreshold
        return HStack(spacing: 8) {
            MeterBar(fraction: gpu.memoryFraction, color: full ? NX.warning : NX.data, height: 5)
            Text(L("%@/%@ GB", NXFormat.number((gpu.memoryUsedMiB ?? 0) / 1_024, digits: 1), NXFormat.number((gpu.memoryTotalMiB ?? 0) / 1_024, digits: 0)))
                .font(NX.Font.caption).monospacedDigit().frame(width: 76, alignment: .trailing)
        }
    }

    private var temperature: some View {
        Text(NXFormat.temperature(gpu.temperatureC).replacingOccurrences(of: ".0", with: "")).font(NX.Font.caption).monospacedDigit()
    }
}

// MARK: - Editor

struct ServerEditor: View {
    @State var server: ServerConfig
    var isNew: Bool
    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss
    @State private var tagsText = ""
    @State private var keyPath = ""
    @State private var useKey = false
    @State private var error: String?

    init(server: ServerConfig, isNew: Bool) {
        _server = State(initialValue: server)
        self.isNew = isNew
        _tagsText = State(initialValue: server.tags.joined(separator: ", "))
        if case .identityFile(let p) = server.auth { _keyPath = State(initialValue: p); _useKey = State(initialValue: true) }
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField(L("Name"), text: $server.name, prompt: Text(L("Server Delta")))
                    Picker(L("SSH host (ssh_config name)"), selection: Binding(get: { server.sshAlias ?? "" }, set: { alias in
                        server.sshAlias = alias.isEmpty ? nil : alias
                        server.useSystemAlias = !alias.isEmpty
                        if let h = container.workspace.ssh.host(alias: alias) {
                            if server.host.isEmpty { server.host = h.host }
                            if server.username.isEmpty { server.username = h.username }
                            server.port = h.port
                            if let key = h.identityFile, keyPath.isEmpty { keyPath = key; useKey = true }
                            if server.name.isEmpty { server.name = h.name }
                        }
                    })) {
                        Text(L("None")).tag("")
                        ForEach(container.workspace.ssh.hosts) { h in Text("\(h.configName) — \(h.name)").tag(h.configName) }
                    }
                    TextField(L("HostName"), text: $server.host, prompt: Text(L("hostname, IPv4 or IPv6")))
                    TextField(L("Port"), value: $server.port, format: .number.grouping(.never))
                    TextField(L("Username"), text: $server.username)
                } header: { Text(L("Connection")) }
                Section {
                    Picker(L("Authentication"), selection: $useKey) {
                        Text(L("SSH agent")).tag(false)
                        Text(L("Identity file")).tag(true)
                    }
                    if useKey {
                        HStack {
                            TextField(L("Key path"), text: $keyPath, prompt: Text(L("/Users/you/.ssh/id_ed25519")))
                            Button(L("Choose…")) {
                                if let url = FilePanels.chooseFile(title: L("Choose an SSH identity file")) { keyPath = url.path }
                            }
                        }
                        Text(L("Only the path is stored. NEXUS never opens or reads the key; ssh uses it directly."))
                            .font(NX.Font.caption).foregroundStyle(NX.textSecondary)
                    }
                } header: { Text(L("Authentication")) } footer: {
                    Text(L("Verify the host key in Terminal first. Alias mode uses the existing SSH configuration and its routes."))
                }
                Section {
                    Picker(L("Poll interval"), selection: $server.pollInterval) {
                        ForEach([10.0, 15, 30, 60, 120, 300, 600], id: \.self) { Text(NXFormat.duration($0)).tag($0) }
                    }
                    TextField(L("Tags"), text: $tagsText, prompt: Text(L("training, a100")))
                    Toggle(L("Collect NVIDIA GPU metrics (nvidia-smi)"), isOn: $server.collectGPU)
                    Toggle(L("Allow listing GPU compute processes"), isOn: $server.allowProcessList).disabled(!server.collectGPU)
                    if server.sshAlias != nil {
                        Toggle(L("Use system SSH alias and routes"), isOn: Binding(get:{ server.useSystemAlias == true },set:{ server.useSystemAlias = $0 }))
                    }
                    Toggle(L("Monitoring enabled"), isOn: $server.monitoringEnabled)
                } header: { Text(L("Monitoring")) }
                Section {
                    LabeledContent(L("VRAM alert at")) {
                        HStack {
                            Slider(value: $server.gpuMemoryAlertThreshold, in: 0.5...0.99)
                            Text(NXFormat.percent(server.gpuMemoryAlertThreshold)).monospacedDigit().frame(width: 40)
                        }
                    }
                    Stepper(L("GPU idle below %@% utilisation", Int(server.gpuIdleUtilizationThreshold)), value: $server.gpuIdleUtilizationThreshold, in: 0...50, step: 1)
                    Stepper(L("…for %@ minutes", Int(server.gpuIdleMinutes)), value: $server.gpuIdleMinutes, in: 1...240, step: 1)
                } header: { Text(L("Alerts")) }
                Section {
                    TextField(L("Notes"), text: $server.notes, axis: .vertical).lineLimit(2...4)
                }
            }
            .formStyle(.grouped)
            if let error {
                Text(error).font(NX.Font.callout).foregroundStyle(NX.critical).padding(.horizontal, 20).frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                if container.mode == .simulation {
                    Label(L("Simulation mode: this server will receive simulated data."), systemImage: "theatermasks").font(NX.Font.caption).foregroundStyle(NX.simulated)
                }
                Spacer()
                Button(L("Cancel"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? L("Add Server") : L("Save")) { save() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
            .padding(16)
        }
        .frame(width: 520, height: 680)
    }

    private func save() {
        var s = server
        s.auth = useKey ? .identityFile(path: keyPath) : .agent
        do {
            s.tags = try InputValidator.tags(fromCommaSeparated: tagsText)
            try container.workspace.servers.upsert(s)
            dismiss()
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}
