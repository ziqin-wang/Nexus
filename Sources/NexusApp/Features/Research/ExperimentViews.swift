import SwiftUI
import Charts
import NexusCore

enum ExperimentLayout: String, CaseIterable, Identifiable {
    case table, board, timeline
    var id: String { rawValue }

    var title: String {
        switch self {
        case .table: L("Compare")
        case .board: L("Board")
        case .timeline: L("Timeline")
        }
    }

    var symbol: String {
        switch self {
        case .table: "tablecells"
        case .board: "rectangle.split.3x1"
        case .timeline: "chart.bar.xaxis"
        }
    }
}

struct LayoutPicker: View {
    @Binding var layout: ExperimentLayout

    var body: some View {
        Picker(L("Layout"), selection: $layout) {
            ForEach(ExperimentLayout.allCases) { Label($0.title, systemImage: $0.symbol).labelStyle(.iconOnly).help($0.title).tag($0) }
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.small)
    }
}

/// All experiments across projects, with the filters that matter.
struct AllExperimentsView: View {
    enum Filter: String, CaseIterable, Identifiable {
        case all, active, analysis, finished
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: L("All")
            case .active: L("In Progress")
            case .analysis: L("No Conclusion")
            case .finished: L("Ended")
            }
        }

        func includes(_ t: ResearchTask) -> Bool {
            switch self {
            case .all: true
            case .active: t.status.isActive || t.status == .planned
            case .analysis: t.needsAnalysis
            case .finished: t.status.isFinished
            }
        }
    }

    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router
    @AppStorage("research.allLayout") private var layout = ExperimentLayout.table
    @State private var filter = Filter.all
    @State private var search = ""

    var body: some View {
        let all = container.workspace.research.tasks.sorted { ($0.startedAt ?? $0.createdAt) > ($1.startedAt ?? $1.createdAt) }
        let shown = all.filter { t in
            filter.includes(t) && (search.isEmpty || ([t.name, t.project, t.resultSummary, t.purpose ?? "", t.notes] + t.tags + (t.params ?? []).map { "\($0.name)=\($0.value)" })
                .contains { $0.localizedCaseInsensitiveContains(search) })
        }
        Page(maxWidth: 1200) {
            HStack(spacing: NX.Space.m) {
                Picker(L("Filter"), selection: $filter) { ForEach(Filter.allCases) { Text($0.title).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer(minLength: 0)
                LayoutPicker(layout: $layout)
            }
            if all.isEmpty {
                EmptyStateView(symbol: "flask", title: L("No experiments yet"), message: L("Plan a run with its parameters; results and conclusions follow once it ends.")) {
                    Button(L("New experiment")) { router.research.capture = .experiment }
                }
            } else if shown.isEmpty {
                EmptyStateView(symbol: "magnifyingglass", title: L("No matches"), message: L("Try another filter or search term."))
            } else {
                ExperimentCollection(tasks: shown, comparison: nil, layout: layout)
            }
        }
        .searchable(text: $search, placement: .toolbar, prompt: L("Name, parameter, conclusion…"))
    }
}

struct ExperimentCollection: View {
    var tasks: [ResearchTask]
    /// Present when the experiments belong to one project and can be compared.
    var comparison: ResearchComparison?
    var layout: ExperimentLayout

    var body: some View {
        switch layout {
        case .table: ExperimentTable(tasks: tasks, comparison: comparison)
        case .board: ExperimentBoard(tasks: tasks, showProject: comparison == nil)
        case .timeline: ExperimentTimeline(tasks: tasks)
        }
    }
}

/// Which metric decides, and in which direction.
struct GoalMenu: View {
    var project: ResearchProject
    var comparison: ResearchComparison
    @Environment(AppContainer.self) private var container

    var body: some View {
        let store = container.workspace.research
        if let goal = comparison.goal {
            Menu {
                Section(L("Judge by")) {
                    ForEach(comparison.metrics, id: \.self) { m in
                        Toggle(m, isOn: Binding(get: { m == goal.metric }, set: { _ in
                            store.edit(project.id) { $0.goal = ResearchGoal(metric: m, higherIsBetter: ResearchComparison.higherIsBetter(m)) }
                        }))
                    }
                }
                Section(L("Better is")) {
                    Toggle(L("Higher"), isOn: Binding(get: { goal.higherIsBetter }, set: { _ in store.edit(project.id) { $0.goal = ResearchGoal(metric: goal.metric, higherIsBetter: true) } }))
                    Toggle(L("Lower"), isOn: Binding(get: { !goal.higherIsBetter }, set: { _ in store.edit(project.id) { $0.goal = ResearchGoal(metric: goal.metric, higherIsBetter: false) } }))
                }
            } label: {
                Text("\(goal.metric) \(goal.higherIsBetter ? "↑" : "↓")").font(NX.Font.callout)
            }
            .menuStyle(.borderlessButton).tint(NX.textSecondary).fixedSize()
            .help(L("The metric that decides which experiment is best"))
        }
    }
}

// MARK: - Table

/// Experiments side by side. Only what differs gets a column, and only as many as fit; the rest
/// is one click away in the inspector.
struct ExperimentTable: View {
    var tasks: [ResearchTask]
    var comparison: ResearchComparison?
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router
    @State private var width: CGFloat = 800
    @State private var sort: Column?
    @State private var ascending = true

    enum Column: Hashable {
        case name, param(String), metric(String), server, runtime, started

        var title: String {
            switch self {
            case .name: L("Experiment")
            case .param(let n), .metric(let n): n
            case .server: L("Server")
            case .runtime: L("Runtime")
            case .started: L("Started")
            }
        }

        var width: CGFloat {
            switch self {
            case .name: 0
            case .param: 84
            case .metric: 118
            case .server: 120
            case .runtime: 96
            case .started: 80
            }
        }

        var alignment: Alignment { if case .metric = self { .trailing } else if self == .runtime { .trailing } else { .leading } }
    }

    private var columns: [Column] {
        var wanted: [Column]
        if let c = comparison {
            wanted = c.metrics.prefix(1).map { .metric($0) } + c.params.prefix(3).map { .param($0) } + c.metrics.dropFirst().prefix(3).map { .metric($0) } + [.runtime] + c.params.dropFirst(3).prefix(3).map { .param($0) }
        } else {
            wanted = [.started, .runtime, .server]
        }
        var room = width - 240, kept: [Column] = []
        for c in wanted where room >= c.width + 12 {
            kept.append(c)
            room -= c.width + 12
        }
        // Parameters lead to metrics when read from left to right.
        func order(_ c: Column) -> Int { switch c { case .param: 0; case .metric: 1; default: 2 } }
        return kept.enumerated().sorted { (order($0.element), $0.offset) < (order($1.element), $1.offset) }.map(\.element)
    }

    private var sorted: [ResearchTask] {
        guard let sort else { return tasks }
        let up = ascending
        func by<V: Comparable>(_ value: (ResearchTask) -> V?) -> [ResearchTask] {
            tasks.sorted { a, b in
                switch (value(a), value(b)) {
                case (let x?, let y?): up ? x < y : x > y
                case (.some, nil): true
                default: false
                }
            }
        }
        func mixed(_ get: @escaping (ResearchTask) -> ResearchMetric?) -> [ResearchTask] {
            tasks.contains { get($0)?.number != nil } ? by { get($0)?.number } : by { get($0)?.value }
        }
        switch sort {
        case .name: return by { $0.name.lowercased() }
        case .param(let n): return mixed { $0.param(n) }
        case .metric(let n):
            if let comparison, tasks.contains(where: { comparison.number($0, n) != nil }) { return by { comparison.number($0, n) } }
            return mixed { $0.metric(n) }
        case .server: return by { container.workspace.servers.server($0.serverID)?.name }
        case .runtime: return by { $0.runtime(now: .now) }
        case .started: return by { $0.startedAt }
        }
    }

    var body: some View {
        let columns = self.columns
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                header(.name).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 27)
                ForEach(columns, id: \.self) { c in header(c).frame(width: c.width, alignment: c.alignment) }
            }
            .padding(.horizontal, 8).padding(.bottom, 4)
            Rectangle().fill(NX.hairline).frame(height: 1)
            LazyVStack(spacing: 0) {
                ForEach(sorted) { t in row(t, columns) }
            }
        }
        .padding(.horizontal, -8)
        .offeredWidth($width)
    }

    private func header(_ c: Column) -> some View {
        Button {
            if sort == c {
                if ascending { ascending = false } else { sort = nil }
            } else { sort = c; ascending = true }
        } label: {
            HStack(spacing: 3) {
                Text(c.title).lineLimit(1)
                if sort == c { Image(systemName: ascending ? "chevron.up" : "chevron.down").font(.system(size: 8, weight: .bold)) }
            }
            .font(NX.Font.caption).foregroundStyle(sort == c ? NX.textPrimary : NX.textSecondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L("Sort by %@", c.title))
    }

    private func row(_ t: ResearchTask, _ columns: [Column]) -> some View {
        Button { router.research.selection = router.research.selection == t.id ? nil : t.id } label: {
            HStack(spacing: 12) {
                HStack(spacing: 9) {
                    Image(systemName: t.status.symbol).font(.system(size: 13)).foregroundStyle(t.status.tone.color).frame(width: 18).help(t.status.title)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(t.name).font(NX.Font.body).lineLimit(1)
                            if comparison?.baseline?.id == t.id { TagChip(text: L("Baseline")) }
                        }
                        Text(caption(t)).font(NX.Font.caption).foregroundStyle(NX.textSecondary).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                ForEach(columns, id: \.self) { c in cell(t, c).frame(width: c.width, alignment: c.alignment) }
            }
            .padding(.horizontal, 8)
            .frame(minHeight: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverHighlight(radius: NX.Radius.small, selected: router.research.selection == t.id)
        .contextMenu { ExperimentActions(task: t) }
        .accessibilityLabel("\(t.name), \(t.status.title), \(caption(t))")
    }

    /// What it means comes first; without a conclusion, what is known about its state.
    private func caption(_ t: ResearchTask) -> String {
        var parts: [String] = comparison == nil ? [t.project] : []
        if let v = t.verdict { parts.append(v.title) }
        if !t.resultSummary.isEmpty { parts.append(t.resultSummary) }
        else if t.needsAnalysis { parts.append(L("no conclusion yet")) }
        else if t.verdict == nil {
            parts.append(t.status.title)
            if let why = t.purpose { parts.append(why) }
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private func cell(_ t: ResearchTask, _ c: Column) -> some View {
        switch c {
        case .name: EmptyView()
        case .param(let n): plain(t.param(n)?.value)
        case .server: plain(container.workspace.servers.server(t.serverID)?.name)
        case .runtime: plain(t.runtime(now: .now).map { NXFormat.duration($0) })
        case .started: plain(t.startedAt.map(NXFormat.day))
        case .metric(let n):
            if let m = t.metric(n) {
                let decisive = comparison?.goal?.metric.caseInsensitiveCompare(n) == .orderedSame
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if let d = comparison?.delta(t, metric: n), let r = d.relative {
                        Text(NXFormat.signedPercent(r)).font(NX.Font.caption).foregroundStyle(d.better == true ? NX.goodText : NX.textTertiary)
                    }
                    Text(m.value).font(decisive && comparison?.best == t.id ? NX.Font.body.weight(.semibold) : NX.Font.body)
                        .foregroundStyle(decisive && comparison?.best == t.id ? NX.accent : NX.textPrimary)
                }
                .monospacedDigit().lineLimit(1)
                .help(decisive && comparison?.best == t.id ? L("Best result") : "\(n) = \(m.value)")
            } else { plain(nil) }
        }
    }

    private func plain(_ text: String?) -> some View {
        Text(text ?? "–").font(NX.Font.callout).monospacedDigit().foregroundStyle(text == nil ? NX.textTertiary : NX.textSecondary).lineLimit(1).help(text ?? "")
    }
}

// MARK: - Board

struct ExperimentBoard: View {
    var tasks: [ResearchTask]
    var showProject: Bool
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router
    @State private var targeted: ResearchStatus?

    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: NX.Space.s) {
                ForEach(ResearchStatus.boardColumns, id: \.self) { column($0).frame(minWidth: 148, maxWidth: .infinity) }
            }
            .containerRelativeFrame(.horizontal) { width, _ in max(width, 148 * 5 + 32) }
        }
        .scrollIndicators(.automatic)
    }

    private func column(_ status: ResearchStatus) -> some View {
        let items = tasks.filter { $0.status == status || (status == .running && $0.status == .paused) || (status == .failed && $0.status == .cancelled) }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(status.title).font(NX.Font.captionMedium).foregroundStyle(NX.textSecondary)
                Text(items.isEmpty ? "" : "\(items.count)").font(NX.Font.caption).foregroundStyle(NX.textTertiary).monospacedDigit()
            }
            .padding(.horizontal, 4).padding(.bottom, 2)
            ForEach(items) { t in card(t) }
            Spacer(minLength: 40)
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(targeted == status ? NX.selection : NX.surface, in: RoundedRectangle(cornerRadius: NX.Radius.medium, style: .continuous))
        .dropDestination(for: String.self) { ids, _ in
            for s in ids { if let id = UUID(uuidString: s) { container.workspace.research.setStatus(id, status) } }
            return true
        } isTargeted: { targeted = $0 ? status : (targeted == status ? nil : targeted) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("%@ column", status.title))
    }

    private func card(_ t: ResearchTask) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(t.name).font(NX.Font.body).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            if showProject { Text(t.project).font(NX.Font.caption).foregroundStyle(NX.textSecondary).lineLimit(1) }
            if t.status == .running {
                if let p = t.estimatedProgress(now: .now) { MeterBar(fraction: p, color: NX.accent, height: 3) }
                Text(NXFormat.duration(t.runtime(now: .now))).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
            } else if t.status == .paused || t.status == .cancelled {
                Text(t.status.title).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
            } else if t.needsAnalysis {
                Text(L("no conclusion yet")).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
            } else if let m = t.metrics.first {
                Text("\(m.name) \(m.value)").font(NX.Font.caption).monospacedDigit().foregroundStyle(NX.textTertiary).lineLimit(1)
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(NX.raised, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(router.research.selection == t.id ? NX.accent : NX.hairline))
        .contentShape(Rectangle())
        .onTapGesture { router.research.selection = t.id }
        .draggable(t.id.uuidString)
        .contextMenu { ExperimentActions(task: t) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(L("Drag to another column to change status"))
    }
}

// MARK: - Timeline

struct ExperimentTimeline: View {
    var tasks: [ResearchTask]
    @Environment(Router.self) private var router
    @State private var days = 30

    var body: some View {
        let now = Date(), start = now.addingTimeInterval(-Double(days) * 86_400)
        let rows = tasks.filter { t in t.startedAt.map { (t.endedAt ?? now) >= start && $0 <= now } ?? false }
        VStack(alignment: .leading, spacing: NX.Space.m) {
            HStack(spacing: NX.Space.m) {
                Picker(L("Range"), selection: $days) {
                    Text(L("7 days")).tag(7)
                    Text(L("30 days")).tag(30)
                    Text(L("90 days")).tag(90)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.small)
                Spacer()
                ForEach([ResearchStatus.running, .completed, .failed], id: \.self) { LegendSwatch(color: color($0), label: $0.title) }
            }
            if rows.isEmpty {
                Text(L("No experiments ran in this period.")).font(NX.Font.callout).foregroundStyle(NX.textSecondary).padding(.vertical, NX.Space.l)
            } else {
                Chart(rows) { t in
                    BarMark(xStart: .value(L("Start"), max(t.startedAt ?? now, start)), xEnd: .value(L("End"), max(t.endedAt ?? now, (t.startedAt ?? now).addingTimeInterval(Double(days) * 500))),
                            y: .value(L("Experiment"), t.id.uuidString), height: 10)
                        .foregroundStyle(color(t.status))
                        .cornerRadius(3)
                }
                .chartXScale(domain: start...now)
                .chartYScale(domain: rows.map(\.id.uuidString))
                .chartYAxis {
                    AxisMarks(position: .leading) { value in
                        AxisValueLabel(centered: true) {
                            if let id = value.as(String.self), let t = rows.first(where: { $0.id.uuidString == id }) {
                                Text(t.name).font(NX.Font.callout).foregroundStyle(NX.textPrimary).lineLimit(1).frame(width: 170, alignment: .leading)
                            }
                        }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 6)) { _ in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(NX.hairline)
                        AxisValueLabel(format: .nxDateTime.month(.abbreviated).day()).font(.system(size: 10)).foregroundStyle(NX.textTertiary)
                    }
                }
                .chartOverlay { proxy in
                    GeometryReader { geo in
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .onTapGesture { p in
                                guard let frame = proxy.plotFrame, let id = proxy.value(atY: p.y - geo[frame].origin.y, as: String.self) else { return }
                                router.research.selection = UUID(uuidString: id)
                            }
                    }
                }
                .frame(height: CGFloat(rows.count) * 30 + 28)
            }
        }
    }

    private func color(_ s: ResearchStatus) -> Color {
        switch s {
        case .running: NX.accent
        case .failed: NX.critical
        case .completed: NX.data.opacity(0.55)
        default: NX.paused.opacity(0.6)
        }
    }
}
