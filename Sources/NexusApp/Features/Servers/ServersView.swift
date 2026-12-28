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
                .frame(width: compact ? 240 : 290)
            Divider()
            Group {
                if let s = selected {
                    ServerDetail(server: s, compact: compact, onEdit: { editing = s }, onDelete: { confirmDelete = s })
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
            LazyVStack(spacing: 2) {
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

/// A server in the list: its name, and how busy it is.
struct ServerListItem: View {
    var server: ServerConfig
    var runtime: ServerRuntime
    var selected: Bool

    var body: some View {
        let snap = runtime.state.isOnline ? runtime.latest : nil, tone = ServerStateBadge(state: runtime.state).tone
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                StatusDot(tone: tone, size: 7)
                Text(server.name).font(NX.Font.bodyMedium)
                Spacer(minLength: 4)
                // Working as it should is what the dot says already.
                if !runtime.state.isOnline { Text(runtime.state.title).font(NX.Font.caption).foregroundStyle(NX.textSecondary) }
            }
            HStack(spacing: NX.Space.s) {
                meter(L("CPU"), snap?.cpuUsage, NX.cpu, warns: true)
                meter(L("MEM"), snap?.memoryFraction, NX.memory, warns: true)
                if let gpus = snap?.gpus, !gpus.isEmpty { meter(L("GPU"), snap?.averageGPUUtilization.map { $0 / 100 }, NX.gpu) }
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 10).padding(.vertical, 9)
        .hoverHighlight(selected: selected)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }

    private func meter(_ label: String, _ v: Double?, _ color: Color, warns: Bool = false) -> some View {
        VStack(spacing: 3) {
            HStack(spacing: 3) {
                Text(label).foregroundStyle(NX.textTertiary)
                Spacer(minLength: 0)
                Text(v.map { NXFormat.percent($0) } ?? "—").foregroundStyle(NX.textSecondary).monospacedDigit()
            }
            .font(NX.Font.caption).minimumScaleFactor(0.8)
            MeterBar(fraction: v, color: warns ? Tone.load(v, color, warn: 0.9) : color, height: 3)
        }
    }
}

struct ServerDetail: View {
    var server: ServerConfig
    var compact = false
    var onEdit: () -> Void
    var onDelete: () -> Void
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router
    @State private var range: TimeRange = .fifteenMinutes
    @State private var history: [String: [MetricPoint]] = [:]
    @State private var gpuMetric = GPUMetric.utilisation

    private var store: ServerStore { container.workspace.servers }

    var body: some View {
        let rt = store.runtime[server.id] ?? ServerRuntime()
        let snap = rt.latest
        Page(maxWidth: 980, spacing: 28) {
            VStack(alignment: .leading, spacing: NX.Space.l) {
                header(rt)
                stateNotice(rt)
                if let snap { readings(snap).opacity(rt.state.isOnline ? 1 : 0.6) }
            }
            if let snap {
                trend
                gpus(snap, stale: !rt.state.isOnline)
                processes(snap)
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

    /// The period every chart of the page shows.
    private var domain: ClosedRange<Date> {
        let now = Date()
        return now.addingTimeInterval(-range.duration)...now
    }

    // MARK: Header

    private func header(_ rt: ServerRuntime) -> some View {
        let timing = [
            L("Last sample %@", NXFormat.relative(rt.lastSuccess)),
            server.monitoringEnabled ? rt.nextAttempt.map { L("Next %@", NXFormat.relative($0)) } : nil,
            rt.latest?.collectionLatency.map { L("Query %@", NXFormat.milliseconds($0 * 1_000)) },
        ].compactMap { $0 }
        let state = HStack(spacing: 10) {
            ServerStateBadge(state: rt.state)
            if store.isSimulated { SimulatedBadge() }
        }
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Text(server.name).font(NX.Font.pageTitle).lineLimit(1)
                if !compact { state }
                Spacer(minLength: NX.Space.s)
                controls
            }
            if compact { state }
            // Where it is and how NEXUS signs in. In a narrow window the address has a line of its own.
            if compact {
                address
                FlowLayout(spacing: 10) { access }
            } else {
                HStack(spacing: 10) { address; access }
            }
            ViewThatFits(in: .horizontal) {
                Text(timing.joined(separator: " · "))
                Text(timing.prefix(2).joined(separator: " · "))
                Text(timing[0])
            }
            .font(NX.Font.caption).foregroundStyle(NX.textTertiary).lineLimit(1).monospacedDigit()
        }
    }

    private var controls: some View {
        HStack(spacing: NX.Space.s) {
            Toggle(L("Monitor"), isOn: Binding(get: { server.monitoringEnabled }, set: { store.setMonitoring(server.id, enabled: $0) }))
                .toggleStyle(.switch).controlSize(.mini).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
                .help(L("Polling runs only while this is on"))
            Button { store.refreshNow(server.id) } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.quiet).disabled(!server.monitoringEnabled)
                .help(L("Refresh now (⌘R)")).accessibilityLabel(L("Refresh"))
            Menu {
                Button(L("Edit…"), action: onEdit)
                Divider()
                Button(L("Delete…"), role: .destructive, action: onDelete)
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).tint(NX.textSecondary).menuIndicator(.hidden)
                .help(L("More")).accessibilityLabel(L("More"))
        }
        .fixedSize()
    }

    private var address: some View {
        Text("\(server.username)@\(server.host):\(server.port)").font(NX.Font.mono).foregroundStyle(NX.textSecondary)
            .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
    }

    @ViewBuilder
    private var access: some View {
        Text(server.auth.title).font(NX.Font.callout).foregroundStyle(NX.textSecondary).lineLimit(1).fixedSize()
        if let alias = server.sshAlias {
            Button {
                if let h = container.workspace.ssh.host(alias: alias) { router.selectedHost = h.id }
                router.open(.ssh)
            } label: {
                Text("Host \(alias)").lineLimit(1).fixedSize()
            }
            .buttonStyle(.quiet(NX.accent)).padding(-7)
            .help(L("ssh_config name of this server; opens it in SSH"))
        }
        ForEach(server.tags, id: \.self) { TagChip(text: $0) }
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

    // MARK: Now

    private func readings(_ snap: ServerSnapshot) -> some View {
        let idle = snap.gpus.filter { ($0.utilization ?? 100) <= server.gpuIdleUtilizationThreshold }.count
        let facts = [
            snap.cpuModel,
            snap.load.map { L("Load %@ · %@ · %@", NXFormat.number($0.one, digits: 2), NXFormat.number($0.five, digits: 2), NXFormat.number($0.fifteen, digits: 2)) },
            snap.uptime.map { L("Up %@", NXFormat.duration($0)) },
        ].compactMap { $0 }
        return VStack(alignment: .leading, spacing: NX.Space.s) {
            Card {
                CardColumns(minimum: 110, spacing: NX.Space.xl, lineSpacing: 18, fillsLastRow: false) {
                    Reading(label: L("CPU"), value: NXFormat.percent(snap.cpuUsage), fraction: snap.cpuUsage ?? 0, color: Tone.load(snap.cpuUsage, NX.cpu, warn: 0.9), detail: L("%@ cores", snap.cpuCores.map(String.init) ?? "—"))
                    Reading(
                        label: L("Memory"), value: NXFormat.percent(snap.memoryFraction), fraction: snap.memoryFraction ?? 0, color: Tone.load(snap.memoryFraction, NX.memory, warn: 0.9),
                        detail: NXFormat.bytes(snap.memoryUsed) + " / " + NXFormat.bytes(snap.memoryTotal))
                    Reading(
                        label: L("Root disk"), value: NXFormat.percent(snap.diskFraction), fraction: snap.diskFraction ?? 0, color: Tone.load(snap.diskFraction, NX.disk, warn: 0.85),
                        detail: NXFormat.bytes(snap.diskUsed, style: .file) + " / " + NXFormat.bytes(snap.diskTotal, style: .file))
                    if !snap.gpus.isEmpty {
                        let load = snap.averageGPUUtilization.map { $0 / 100 }
                        Reading(label: L("GPU"), value: NXFormat.percent(load), fraction: load ?? 0, color: NX.gpu, detail: L("%@ of %@ idle", idle, snap.gpus.count)).help(L("Average of all GPUs"))
                    }
                }
            }
            FlowLayout(spacing: NX.Space.l) { ForEach(facts, id: \.self) { Text($0).fixedSize() } }
                .font(NX.Font.caption).foregroundStyle(NX.textTertiary).monospacedDigit().textSelection(.enabled)
                .padding(.horizontal, NX.Space.l)
        }
    }

    // MARK: Trend

    /// The two lines are named by the title, so they need no legend; their values now are in the readings.
    private var trend: some View {
        let lines = [
            ChartSeries(id: "cpu", name: L("CPU"), color: NX.cpu, points: points(ServerSeries.cpu(server.id))),
            ChartSeries(id: "mem", name: L("Memory"), color: NX.memory, points: points(ServerSeries.memory(server.id))),
        ]
        return VStack(alignment: .leading, spacing: NX.Space.m) {
            HStack(spacing: compact ? 10 : NX.Space.l) {
                ForEach(lines) { line in
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 1.5).fill(line.color).frame(width: 12, height: 3)
                        Text(line.name).font(NX.Font.sectionTitle)
                    }
                }
                Spacer(minLength: NX.Space.s)
                QuietTabs(title: L("Time range"), selection: $range, options: TimeRange.allCases.map { ($0, $0.title) })
            }
            .lineLimit(1)
            TimeSeriesChart(series: lines, style: .percent, yDomain: 0...100, xDomain: domain, showLegend: false, height: 150)
        }
    }

    // MARK: GPUs

    @ViewBuilder
    private func gpus(_ snap: ServerSnapshot, stale: Bool) -> some View {
        // Only NVIDIA cards are read, so the maker's name says nothing where room is short.
        let models = Set(snap.gpus.map { compact ? $0.name.replacing("NVIDIA ", with: "") : $0.name })
        VStack(alignment: .leading, spacing: NX.Space.xs) {
            SectionTitle(title: L("GPUs"), detail: snap.gpuAvailability != .present ? nil : stale ? L("Last known") : models.count == 1 ? "\(snap.gpus.count) × \(models.first ?? "")" : "\(snap.gpus.count)") {
                if snap.gpuAvailability == .present, !snap.gpus.isEmpty { QuietTabs(title: L("Metric"), selection: $gpuMetric, options: GPUMetric.allCases.map { ($0, $0.title) }) }
            }
            .lineLimit(1)
            switch snap.gpuAvailability {
            case .disabled:
                Text(L("GPU collection is off for this server") + " · " + L("Turn it on in Edit… to query nvidia-smi.")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
            case .notDetected:
                Text(L("No NVIDIA GPU detected (nvidia-smi not found or reported no devices).")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
            case .present:
                GPUTable(
                    server: server, gpus: snap.gpus, metric: gpuMetric, domain: domain, named: models.count > 1, compact: compact,
                    points: { points(gpuMetric == .utilisation ? ServerSeries.gpuUtil(server.id, $0) : ServerSeries.gpuMemory(server.id, $0)) }
                )
                .opacity(stale ? 0.6 : 1)
            }
        }
    }

    @ViewBuilder
    private func processes(_ snap: ServerSnapshot) -> some View {
        if snap.gpuAvailability == .present {
            VStack(alignment: .leading, spacing: NX.Space.xs) {
                SectionTitle(title: L("GPU compute processes"), detail: snap.gpuProcesses.flatMap { $0.isEmpty ? nil : "\($0.count)" }) {
                    if snap.gpuProcesses == nil { Button(L("Allow…"), action: onEdit).buttonStyle(.quiet(NX.accent)).padding(.trailing, -7) }
                }
                if let all = snap.gpuProcesses, !all.isEmpty {
                    QuietTable(
                        all,
                        columns: [
                            .name(L("GPU"), width: 40) { Text($0.gpuIndex.map(String.init) ?? "—") },
                            .name(L("PID"), width: 72) { Text(verbatim: "\($0.pid)").foregroundStyle(NX.textSecondary) },
                            .name(L("Process"), help: { $0.processName }) { Text($0.processName).font(NX.Font.mono) },
                            .figure(L("GPU memory"), width: 100, order: { $0.usedMemoryMiB ?? 0 }) { Text($0.usedMemoryMiB.map { NXFormat.bytes($0 * 1_048_576) } ?? "—") },
                        ])
                } else {
                    Text(snap.gpuProcesses == nil ? L("NEXUS shows per-process GPU usage only if you allow it for this server.") : L("No compute processes running."))
                        .font(NX.Font.callout).foregroundStyle(NX.textSecondary)
                }
            }
        }
    }

    // MARK: Transparency

    private var transparency: some View {
        Fold(title: L("What NEXUS runs on this server")) {
            VStack(alignment: .leading, spacing: NX.Space.s) {
                Text(L("This exact read-only script is the only thing NEXUS executes on the server (assembled from constants; no user input is interpolated):"))
                    .font(NX.Font.caption).foregroundStyle(NX.textSecondary)
                CodeBlock(text: RemoteQuery.script(includeGPU: server.collectGPU, includeProcesses: server.allowProcessList).replacingOccurrences(of: "; echo", with: ";\necho"))
                Text(L("ssh runs with -F none (no ssh_config), BatchMode, an app-owned known_hosts file, and all forwarding disabled."))
                    .font(NX.Font.caption).foregroundStyle(NX.textTertiary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// What the strips of the GPUs show.
enum GPUMetric: CaseIterable {
    case utilisation, memory
    var title: String { self == .utilisation ? L("Utilisation") : L("GPU memory") }
}

/// Every GPU in one row: how it stands now, and how it was used over the period. Pointing at a moment
/// puts its values in place of the current ones.
private struct GPUTable: View {
    var server: ServerConfig
    var gpus: [GPUStat]
    var metric: GPUMetric
    var domain: ClosedRange<Date>
    /// Models differ, so every row says which one it is.
    var named: Bool
    var compact: Bool
    var points: (Int) -> [MetricPoint]
    @State private var pointer: Double?

    var body: some View {
        let series = gpus.map { points($0.index) }
        let shown = domain.fitted(to: series.compactMap(\.first?.date).min())
        Grid(alignment: .leading, horizontalSpacing: compact ? 12 : 20, verticalSpacing: 0) {
            GridRow {
                Text(L("Device"))
                Text(L("Utilisation")).gridColumnAlignment(.trailing)
                Text(L("GPU memory"))
                Text(compact ? L("Temp") : L("Temperature")).gridColumnAlignment(.trailing)
                if !compact { Text(L("Power")).gridColumnAlignment(.trailing) }
                IntensityAxis(domain: shown, pointer: pointer)
            }
            .font(NX.Font.caption).foregroundStyle(NX.textTertiary).frame(height: 26)
            ForEach(Array(gpus.enumerated()), id: \.element.id) { i, g in
                let past = pointer.flatMap { IntensityStrip.value(of: series[i], in: shown, at: $0) }
                GridRow {
                    device(g)
                    Text(metric == .utilisation && pointer != nil ? past.map { NXFormat.percent($0 / 100) } ?? "—" : g.utilization.map { NXFormat.percent($0 / 100) } ?? "—")
                        .fontWeight(.medium).frame(minWidth: 38, alignment: .trailing)
                    memory(g, past: metric == .memory && pointer != nil ? .some(past) : nil)
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(NXFormat.temperature(g.temperatureC).replacingOccurrences(of: ".0", with: ""))
                        if compact { Text(power(g)).font(NX.Font.caption).foregroundStyle(NX.textTertiary) }
                    }
                    .foregroundStyle(NX.textSecondary)
                    if !compact { Text(power(g)).foregroundStyle(NX.textSecondary) }
                    IntensityStrip(points: series[i], domain: shown, pointer: $pointer, color: NX.gpu)
                }
                .frame(height: 38)
                .accessibilityElement(children: .combine)
            }
        }
        .font(NX.Font.callout).monospacedDigit().lineLimit(1)
    }

    private func device(_ g: GPUStat) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Text(L("GPU %@", g.index))
                if (g.utilization ?? 100) <= server.gpuIdleUtilizationThreshold { Text(L("Idle")).font(NX.Font.caption).foregroundStyle(NX.textTertiary) }
            }
            if named { Text(g.name).font(NX.Font.caption).foregroundStyle(NX.textTertiary).truncationMode(.middle).frame(maxWidth: compact ? 90 : 150, alignment: .leading) }
        }
        .fixedSize(horizontal: !named, vertical: true)
    }

    /// Full memory is what usually stops the next job, so it is the one thing here that warns.
    private func memory(_ g: GPUStat, past: Double??) -> some View {
        let full = (g.memoryFraction ?? 0) >= server.gpuMemoryAlertThreshold
        return VStack(alignment: .leading, spacing: 4) {
            if let past {
                Text(past.map { NXFormat.percent($0 / 100) } ?? "—")
            } else {
                Text(L("%@/%@ GB", NXFormat.number((g.memoryUsedMiB ?? 0) / 1_024, digits: 1), NXFormat.number((g.memoryTotalMiB ?? 0) / 1_024, digits: 0)))
            }
            MeterBar(fraction: past.map { $0.map { $0 / 100 } } ?? g.memoryFraction, color: full ? NX.warning : NX.gpu)
        }
        .frame(width: compact ? 74 : 96)
    }

    private func power(_ g: GPUStat) -> String {
        let now = g.powerDrawW.map { "\(Int($0))" } ?? "—"
        return compact ? now + " W" : L("%@ / %@ W", now, g.powerLimitW.map { "\(Int($0))" } ?? "—")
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
