import SwiftUI
import Charts
import NexusCore
import UniformTypeIdentifiers

enum ResearchLayout: String, CaseIterable, Identifiable {
    case list = "List", board = "Board", timeline = "Timeline"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .list: "list.bullet"
        case .board: "rectangle.split.3x1"
        case .timeline: "chart.bar.xaxis"
        }
    }
}

extension ResearchStatus {
    var tone: Tone {
        switch self {
        case .planned: .neutral
        case .queued: .info
        case .running: .info
        case .paused: .paused
        case .completed: .good
        case .failed: .critical
        case .cancelled: .paused
        }
    }

    var symbol: String {
        switch self {
        case .planned: "circle.dashed"
        case .queued: "clock"
        case .running: "play.circle.fill"
        case .paused: "pause.circle"
        case .completed: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        case .cancelled: "slash.circle"
        }
    }
}

struct ResearchView: View {
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router
    @State private var layout: ResearchLayout = .board
    @State private var project: String = ""
    @State private var statusFilter: ResearchStatus?
    @State private var search = ""
    @State private var editing: ResearchTask?

    private var store: ResearchStore { container.workspace.research }

    private var filtered: [ResearchTask] {
        store.tasks.filter { t in
            (project.isEmpty || t.project == project)
            && (statusFilter == nil || t.status == statusFilter)
            && (search.isEmpty || t.name.localizedCaseInsensitiveContains(search) || t.notes.localizedCaseInsensitiveContains(search) || t.tags.contains { $0.localizedCaseInsensitiveContains(search) })
        }
        .sorted { ($0.startedAt ?? $0.createdAt) > ($1.startedAt ?? $1.createdAt) }
    }

    var body: some View {
        @Bindable var router = router
        VStack(spacing: 0) {
            filterBar
            Divider()
            Group {
                if store.tasks.isEmpty {
                    EmptyStateView(symbol: "flask", title: L("No experiments yet"),
                                   message: L("Track experiment metadata: project, server, GPUs, timing and results. NEXUS never starts, stops or changes real jobs.")) {
                        Button(L("New Experiment…")) { editing = newTask() }.buttonStyle(.borderedProminent)
                    }
                    .frame(maxHeight: .infinity)
                } else {
                    switch layout {
                    case .list: ResearchList(tasks: filtered, onOpen: { editing = $0 })
                    case .board: ResearchBoard(tasks: filtered, onOpen: { editing = $0 })
                    case .timeline: ResearchTimeline(tasks: filtered, onOpen: { editing = $0 })
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(NX.canvas)
        .navigationTitle(L("Research Tasks"))
        .navigationSubtitle(L("%@ running · %@ total", store.running.count, store.tasks.count))
        .searchable(text: $search, placement: .toolbar, prompt: L("Search experiments"))
        .toolbar {
            ModeToolbarBadge()
            ToolbarItem(placement: .principal) {
                Picker(L("Layout"), selection: $layout) {
                    ForEach(ResearchLayout.allCases) { Text(L($0.rawValue)).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            ToolbarItem(placement: .primaryAction) {
                Button { editing = newTask() } label: { Label(L("New Experiment"), systemImage: "plus") }.help(L("New experiment (⌘N)"))
            }
        }
        .sheet(item: $editing) { t in ResearchEditor(task: t, isNew: !store.tasks.contains { $0.id == t.id }) }
        .onChange(of: router.newItemRequest) { editing = newTask() }
        .onAppear {
            if let id = router.selectedTask, let t = store.tasks.first(where: { $0.id == id }) {
                editing = t
                router.selectedTask = nil
            }
        }
    }

    private func newTask() -> ResearchTask {
        ResearchTask(name: "", project: project.isEmpty ? (store.projects.first ?? "") : project)
    }

    private var filterBar: some View {
        HStack(spacing: NX.Space.m) {
            Picker(L("Project"), selection: $project) {
                Text(L("All projects")).tag("")
                ForEach(store.projects, id: \.self) { Text($0).tag($0) }
            }
            .fixedSize()
            Picker(L("Status"), selection: $statusFilter) {
                Text(L("Any status")).tag(ResearchStatus?.none)
                ForEach(ResearchStatus.allCases, id: \.self) { Text($0.title).tag(ResearchStatus?.some($0)) }
            }
            .fixedSize()
            Spacer()
            ForEach([ResearchStatus.running, .queued, .completed, .failed], id: \.self) { s in
                let n = store.tasks.filter { $0.status == s }.count
                HStack(spacing: 4) {
                    Image(systemName: s.symbol).foregroundStyle(s.tone.color).font(.system(size: 10))
                    Text("\(s.title) \(n)").font(NX.Font.caption).foregroundStyle(NX.textSecondary).monospacedDigit()
                }
            }
            if store.simulated { SimulatedBadge(compact: true) }
        }
        .controlSize(.small)
        .padding(.horizontal, NX.Space.l)
        .padding(.vertical, 8)
        .background(NX.surface)
    }
}

// MARK: - List

struct ResearchList: View {
    var tasks: [ResearchTask]
    var onOpen: (ResearchTask) -> Void
    @Environment(AppContainer.self) private var container
    @State private var selection: UUID?

    var body: some View {
        let servers = container.workspace.servers
        Table(tasks, selection: $selection) {
            TableColumn(L("Status")) { t in StatusPill(tone: t.status.tone, text: t.status.title, compact: true) }.width(min: 80, ideal: 92)
            TableColumn(L("Experiment")) { t in
                VStack(alignment: .leading, spacing: 1) {
                    Text(t.name).font(NX.Font.bodyMedium)
                    Text(t.project).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
                }
            }.width(min: 200, ideal: 280)
            TableColumn(L("Server")) { t in Text(servers.server(t.serverID)?.name ?? "—").foregroundStyle(NX.textSecondary) }.width(min: 90, ideal: 120)
            TableColumn(L("GPUs")) { t in Text(t.gpuIndices.isEmpty ? "—" : t.gpuIndices.map(String.init).joined(separator: ",")).monospacedDigit() }.width(70)
            TableColumn(L("Started")) { t in Text(t.startedAt.map(NXFormat.dateTime) ?? "—").foregroundStyle(NX.textSecondary) }.width(min: 110, ideal: 130)
            TableColumn(L("Runtime")) { t in Text(NXFormat.duration(t.runtime(now: .now))).monospacedDigit() }.width(80)
            TableColumn(L("Result")) { t in Text(t.resultSummary).foregroundStyle(NX.textSecondary).lineLimit(1) }
        }
        .contextMenu(forSelectionType: UUID.self) { ids in
            if let id = ids.first, let t = tasks.first(where: { $0.id == id }) {
                Button(L("Open…")) { onOpen(t) }
                Menu(L("Set Status")) {
                    ForEach(ResearchStatus.allCases, id: \.self) { s in Button(s.title) { container.workspace.research.setStatus(id, s) } }
                }
            }
        } primaryAction: { ids in
            if let id = ids.first, let t = tasks.first(where: { $0.id == id }) { onOpen(t) }
        }
    }
}

// MARK: - Board

struct ResearchBoard: View {
    var tasks: [ResearchTask]
    var onOpen: (ResearchTask) -> Void
    @Environment(AppContainer.self) private var container
    @State private var targeted: ResearchStatus?

    var body: some View {
        GeometryReader { geo in
            let columns = CGFloat(ResearchStatus.boardColumns.count)
            let width = max(180, (geo.size.width - NX.Space.l * 2 - NX.Space.m * (columns - 1)) / columns)
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: NX.Space.m) {
                    ForEach(ResearchStatus.boardColumns, id: \.self) { status in
                        column(status).frame(width: width)
                    }
                }
                .padding(NX.Space.l)
                .frame(minHeight: geo.size.height, alignment: .top)
            }
        }
    }

    private func column(_ status: ResearchStatus) -> some View {
        let items = tasks.filter { $0.status == status || (status == .running && $0.status == .paused) || (status == .failed && $0.status == .cancelled) }
        return VStack(alignment: .leading, spacing: NX.Space.s) {
            HStack(spacing: 6) {
                Image(systemName: status.symbol).foregroundStyle(status.tone.color).font(.system(size: 11, weight: .semibold))
                Text(status.title).font(NX.Font.cardTitle)
                Text("\(items.count)").font(NX.Font.caption).foregroundStyle(NX.textTertiary).monospacedDigit()
                Spacer()
            }
            .padding(.horizontal, 4)
            ScrollView {
                LazyVStack(spacing: NX.Space.s) {
                    ForEach(items) { t in
                        ResearchCardView(task: t)
                            .onTapGesture { onOpen(t) }
                            .draggable(t.id.uuidString)
                    }
                    if items.isEmpty {
                        Text(L("Drop experiments here")).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
                            .frame(maxWidth: .infinity).padding(.vertical, 24)
                    }
                }
            }
        }
        .padding(10)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(targeted == status ? NX.selection : NX.track.opacity(0.45), in: RoundedRectangle(cornerRadius: NX.Radius.card, style: .continuous))
        .dropDestination(for: String.self) { ids, _ in
            for s in ids { if let id = UUID(uuidString: s) { container.workspace.research.setStatus(id, status) } }
            return true
        } isTargeted: { targeted = $0 ? status : (targeted == status ? nil : targeted) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("%@ column", status.title))
    }
}

struct ResearchCardView: View {
    var task: ResearchTask
    @Environment(AppContainer.self) private var container

    var body: some View {
        let server = container.workspace.servers.server(task.serverID)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                Text(task.name).font(NX.Font.bodyMedium).lineLimit(2)
                Spacer(minLength: 4)
                if task.status == .paused || task.status == .cancelled { StatusPill(tone: task.status.tone, text: task.status.title, compact: true) }
            }
            Text(task.project).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
            if let server {
                HStack(spacing: 4) {
                    Image(systemName: "server.rack").font(.system(size: 9))
                    Text(server.name)
                    if !task.gpuIndices.isEmpty { Text("· GPU \(task.gpuIndices.map(String.init).joined(separator: ","))") }
                }
                .font(NX.Font.caption).foregroundStyle(NX.textTertiary)
                if task.status == .running, let rt = container.workspace.servers.runtime[server.id], let snap = rt.latest, rt.state.isOnline {
                    let gpus = snap.gpus.filter { task.gpuIndices.contains($0.index) }
                    if !gpus.isEmpty {
                        HStack(spacing: 2) {
                            ForEach(gpus) { g in GPUCell(utilization: g.utilization, memory: g.memoryFraction).frame(width: 10, height: 14) }
                            Text(L("live GPU load")).font(.system(size: 9)).foregroundStyle(NX.textTertiary).padding(.leading, 3)
                        }
                    }
                }
            }
            if task.status == .running {
                TimelineView(.periodic(from: .now, by: 30)) { ctx in
                    VStack(alignment: .leading, spacing: 3) {
                        MeterBar(fraction: task.estimatedProgress(now: ctx.date), color: NX.accent, height: 4)
                        Text(L("Running %@", NXFormat.duration(task.runtime(now: ctx.date)))).font(.system(size: 10)).foregroundStyle(NX.textTertiary)
                    }
                }
            } else if task.status.isFinished, let rt = task.runtime(now: .now) {
                Text(L("Ran %@", NXFormat.duration(rt))).font(.system(size: 10)).foregroundStyle(NX.textTertiary)
            }
            if !task.resultSummary.isEmpty {
                Text(task.resultSummary).font(NX.Font.caption).foregroundStyle(NX.textSecondary).lineLimit(2)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(NX.surface, in: RoundedRectangle(cornerRadius: NX.Radius.medium, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: NX.Radius.medium, style: .continuous).strokeBorder(NX.hairline))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint(L("Drag to another column to change status"))
    }
}

// MARK: - Timeline

struct ResearchTimeline: View {
    var tasks: [ResearchTask]
    var onOpen: (ResearchTask) -> Void
    @State private var days = 7

    var body: some View {
        let now = Date()
        let start = now.addingTimeInterval(-Double(days) * 86_400)
        let rows = tasks.filter { t in
            guard let s = t.startedAt else { return false }
            return (t.endedAt ?? now) >= start && s <= now
        }
        Page {
            Card {
                VStack(alignment: .leading, spacing: NX.Space.m) {
                    CardHeader(L("Experiment timeline"), symbol: "chart.bar.xaxis", subtitle: L("Bars span start to end; running experiments extend to now")) {
                        Picker("", selection: $days) {
                            Text(L("24 hours")).tag(1)
                            Text(L("7 days")).tag(7)
                            Text(L("30 days")).tag(30)
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                    }
                    if rows.isEmpty {
                        Text(L("No experiments ran in this period.")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
                    } else {
                        Chart(rows) { t in
                            BarMark(xStart: .value(L("Start"), max(t.startedAt ?? now, start)), xEnd: .value(L("End"), t.endedAt ?? now),
                                    y: .value(L("Experiment"), t.name))
                                .foregroundStyle(t.status.tone.color.opacity(t.status == .running ? 0.85 : 0.65))
                                .cornerRadius(4)
                                .annotation(position: .overlay, alignment: .leading) {
                                    Text(NXFormat.duration(t.runtime(now: now))).font(.system(size: 9, weight: .semibold)).foregroundStyle(.white).padding(.leading, 4)
                                }
                        }
                        .chartXScale(domain: start...now)
                        .chartYAxis { AxisMarks { _ in AxisValueLabel().font(.system(size: 11)) } }
                        .chartXAxis {
                            AxisMarks(values: .automatic(desiredCount: 6)) { _ in
                                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(NX.hairline)
                                AxisValueLabel(format: days == 1 ? .nxDateTime.hour() : .nxDateTime.month(.abbreviated).day()).font(.system(size: 10))
                            }
                        }
                        .frame(height: max(140, CGFloat(rows.count) * 34 + 40))
                        HStack(spacing: NX.Space.m) {
                            ForEach([ResearchStatus.running, .completed, .failed, .paused], id: \.self) { s in
                                HStack(spacing: 4) {
                                    RoundedRectangle(cornerRadius: 2).fill(s.tone.color).frame(width: 12, height: 8)
                                    Text(s.title).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
                                }
                            }
                        }
                    }
                }
            }
            Card {
                VStack(alignment: .leading, spacing: NX.Space.s) {
                    CardHeader(L("History"), symbol: "clock.arrow.circlepath")
                    ForEach(tasks.filter { $0.status.isFinished }.sorted { ($0.endedAt ?? .distantPast) > ($1.endedAt ?? .distantPast) }.prefix(20)) { t in
                        HStack(spacing: 10) {
                            Image(systemName: t.status.symbol).foregroundStyle(t.status.tone.color)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(t.name).font(NX.Font.callout)
                                Text("\(t.project) · \(t.endedAt.map(NXFormat.dateTime) ?? "—")").font(NX.Font.caption).foregroundStyle(NX.textTertiary)
                            }
                            Spacer()
                            Text(t.resultSummary).font(NX.Font.caption).foregroundStyle(NX.textSecondary).lineLimit(1).frame(maxWidth: 280, alignment: .trailing)
                        }
                        .padding(.vertical, 3)
                        .contentShape(Rectangle())
                        .onTapGesture { onOpen(t) }
                    }
                }
            }
        }
    }
}

// MARK: - Editor

struct ResearchEditor: View {
    @State var task: ResearchTask
    var isNew: Bool
    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss
    @State private var tagsText = ""
    @State private var gpuText = ""
    @State private var hasStart = false
    @State private var hasEnd = false
    @State private var expectedHours: Double = 0
    @State private var logKind = 0
    @State private var logPath = ""
    @State private var remoteRef = ""
    @State private var logTail: String?
    @State private var logError: String?
    @State private var metricsText = ""
    @State private var error: String?

    init(task: ResearchTask, isNew: Bool) {
        _task = State(initialValue: task)
        self.isNew = isNew
        _tagsText = State(initialValue: task.tags.joined(separator: ", "))
        _gpuText = State(initialValue: task.gpuIndices.map(String.init).joined(separator: ", "))
        _hasStart = State(initialValue: task.startedAt != nil)
        _hasEnd = State(initialValue: task.endedAt != nil)
        _expectedHours = State(initialValue: (task.expectedDuration ?? 0) / 3_600)
        _metricsText = State(initialValue: task.metrics.map { "\($0.name)=\($0.value)" }.joined(separator: "\n"))
        switch task.logSource {
        case .none: break
        case .localFile(let p): _logKind = State(initialValue: 1); _logPath = State(initialValue: p)
        case .remoteReference(let r): _logKind = State(initialValue: 2); _remoteRef = State(initialValue: r)
        }
    }

    var body: some View {
        let servers = container.workspace.servers
        VStack(spacing: 0) {
            Form {
                Section(L("Experiment")) {
                    TextField(L("Name"), text: $task.name)
                    TextField(L("Project"), text: $task.project)
                    Picker(L("Status"), selection: $task.status) { ForEach(ResearchStatus.allCases, id: \.self) { Label($0.title, systemImage: $0.symbol).tag($0) } }
                    TextField(L("Tags"), text: $tagsText, prompt: Text(L("comma separated")))
                }
                Section(L("Resources")) {
                    Picker(L("Server"), selection: $task.serverID) {
                        Text(L("None")).tag(UUID?.none)
                        ForEach(servers.servers) { Text($0.name).tag(UUID?.some($0.id)) }
                    }
                    TextField(L("GPU indices"), text: $gpuText, prompt: Text("0, 1, 2, 3"))
                }
                Section(L("Timing")) {
                    Toggle(L("Started"), isOn: $hasStart)
                    if hasStart {
                        DatePicker(L("Start"), selection: Binding(get: { task.startedAt ?? .now }, set: { task.startedAt = $0 }))
                    }
                    Toggle(L("Ended"), isOn: $hasEnd)
                    if hasEnd {
                        DatePicker(L("End"), selection: Binding(get: { task.endedAt ?? .now }, set: { task.endedAt = $0 }))
                    }
                    LabeledContent(L("Expected duration")) {
                        HStack {
                            TextField("", value: $expectedHours, format: .number.precision(.fractionLength(0...1))).frame(width: 60)
                            Text(L("hours")).foregroundStyle(NX.textSecondary)
                        }
                    }
                    if let rt = task.runtime(now: .now) { LabeledContent(L("Runtime"), value: NXFormat.duration(rt, units: 3)) }
                }
                Section {
                    Picker(L("Log source"), selection: $logKind) {
                        Text(L("None")).tag(0)
                        Text(L("Local file")).tag(1)
                        Text(L("Remote path (reference only)")).tag(2)
                    }
                    if logKind == 1 {
                        HStack {
                            TextField(L("Path"), text: $logPath)
                            Button(L("Choose…")) { if let u = FilePanels.chooseFile(title: L("Choose a log file")) { logPath = u.path } }
                        }
                        Button(L("Show Last 64 KB")) { Task { await loadTail() } }.disabled(logPath.isEmpty)
                        if let logTail {
                            ScrollView {
                                Text(logTail).font(NX.Font.monoSmall).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(height: 140)
                            .padding(6)
                            .background(NX.sunken, in: RoundedRectangle(cornerRadius: 6))
                        }
                        if let logError { Text(logError).font(NX.Font.caption).foregroundStyle(NX.critical) }
                    }
                    if logKind == 2 {
                        TextField(L("Remote path"), text: $remoteRef, prompt: Text("/data/runs/exp/train.log"))
                    }
                } header: { Text(L("Logs")) } footer: {
                    Text(L("A local log is read only when you press the button. Remote paths are stored as a reference; NEXUS does not fetch them."))
                }
                Section(L("Results")) {
                    TextField(L("Summary"), text: $task.resultSummary, axis: .vertical).lineLimit(2...4)
                    TextField(L("Metrics (one name=value per line)"), text: $metricsText, axis: .vertical).lineLimit(2...6).font(NX.Font.mono)
                    TextField(L("Notes"), text: $task.notes, axis: .vertical).lineLimit(3...8)
                }
            }
            .formStyle(.grouped)
            if let error { Text(error).foregroundStyle(NX.critical).font(NX.Font.callout).padding(.horizontal, 20).frame(maxWidth: .infinity, alignment: .leading) }
            HStack {
                if !isNew {
                    Button(L("Delete"), role: .destructive) { container.workspace.research.delete(task.id); dismiss() }
                }
                Spacer()
                Button(L("Cancel"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? L("Add Experiment") : L("Save")) { save() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
            .padding(16)
        }
        .frame(width: 560, height: 720)
    }

    private func loadTail() async {
        logError = nil
        switch await ResearchStore.readLogTail(path: logPath) {
        case .success(let text): logTail = text.isEmpty ? L("(empty file)") : text
        case .failure(let e): logError = e.localizedDescription; logTail = nil
        }
    }

    private func save() {
        var t = task
        do {
            t.tags = try InputValidator.tags(fromCommaSeparated: tagsText)
            t.gpuIndices = gpuText.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            if !hasStart { t.startedAt = nil }
            if !hasEnd { t.endedAt = nil }
            t.expectedDuration = expectedHours > 0 ? expectedHours * 3_600 : nil
            switch logKind {
            case 1: t.logSource = .localFile(path: logPath)
            case 2: t.logSource = .remoteReference(remoteRef)
            default: t.logSource = .none
            }
            t.metrics = metricsText.split(separator: "\n").compactMap { line in
                let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                guard parts.count == 2, !parts[0].isEmpty else { return nil }
                return ResearchMetric(name: String(parts[0].prefix(40)), value: String(parts[1].prefix(80)))
            }
            try container.workspace.research.upsert(t)
            dismiss()
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}
