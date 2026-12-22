import SwiftUI
import NexusCore

/// Everything that wants attention now, across all projects. Sections without content are not shown.
struct ResearchTodayView: View {
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router

    private var store: ResearchStore { container.workspace.research }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { ctx in
            let agenda = store.agenda()
            if store.projects.isEmpty {
                FirstProject()
            } else {
                GeometryReader { geo in
                    let wide = geo.size.width >= 780
                    Page(maxWidth: 1080, spacing: NX.Space.xl) {
                        Text(NXFormat.longDay(ctx.date)).font(NX.Font.pageTitle).accessibilityAddTraits(.isHeader)
                        TwoWeeks(projects: store.projects.filter { $0.isActive && !$0.onHold }, now: ctx.date)
                        if wide {
                            HStack(alignment: .top, spacing: 48) {
                                VStack(alignment: .leading, spacing: NX.Space.xl) { todos(agenda); analysis(agenda); activity(ctx.date) }.frame(maxWidth: .infinity, alignment: .topLeading)
                                VStack(alignment: .leading, spacing: NX.Space.xl) { runs(agenda, now: ctx.date); milestones(agenda); stalled(agenda) }.frame(width: min(360, geo.size.width * 0.38), alignment: .topLeading)
                            }
                        } else {
                            todos(agenda)
                            runs(agenda, now: ctx.date)
                            analysis(agenda)
                            milestones(agenda)
                            stalled(agenda)
                            activity(ctx.date)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func todos(_ a: ResearchAgenda) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            SectionTitle(title: L("To Do Today"), detail: a.today.isEmpty ? nil : "\(a.today.count)")
            if a.today.isEmpty {
                HStack(spacing: 4) {
                    Text(L("Nothing is due.")).foregroundStyle(NX.textSecondary)
                    Button(L("Add to-do")) { router.research.capture = .todo }.buttonStyle(.quiet(NX.accent))
                }
                .font(NX.Font.body)
            }
            ForEach(a.today) { TodoRow(todo: $0.todo, project: $0.project, showProject: true) }
        }
        let next = a.soon + a.next
        if !next.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                SectionTitle(title: L("Up Next"))
                ForEach(next.prefix(10)) { TodoRow(todo: $0.todo, project: $0.project, showProject: true) }
            }
        }
    }

    /// Appears once there is a rhythm to see.
    @ViewBuilder private func activity(_ now: Date) -> some View {
        let counts = ResearchActivity.perDay(store.projects, store.tasks)
        if counts.count >= 5 {
            VStack(alignment: .leading, spacing: NX.Space.s) {
                SectionTitle(title: L("Activity"), detail: L("Steps done, experiments and log entries per day"))
                ActivityGrid(counts: counts, now: now)
            }
        }
    }

    @ViewBuilder private func runs(_ a: ResearchAgenda, now: Date) -> some View {
        if !a.running.isEmpty || !a.queued.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                SectionTitle(title: L("Running"), detail: a.running.isEmpty ? nil : "\(a.running.count)")
                ForEach(a.running) { RunRow(task: $0, now: now) }
                ForEach(a.queued.prefix(5)) { ExperimentLine(task: $0, detail: L("%@ · queued", $0.project)) }
            }
        }
    }

    @ViewBuilder private func analysis(_ a: ResearchAgenda) -> some View {
        if !a.toAnalyze.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                SectionTitle(title: L("Awaiting a Conclusion"), detail: "\(a.toAnalyze.count)")
                ForEach(a.toAnalyze.prefix(8)) { t in
                    ExperimentLine(task: t, detail: [t.project, t.metrics.first.map { "\($0.name) \($0.value)" }, t.endedAt.map { NXFormat.relative($0) }].compactMap { $0 }.joined(separator: " · "))
                }
            }
        }
    }

    @ViewBuilder private func milestones(_ a: ResearchAgenda) -> some View {
        if !a.milestones.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                SectionTitle(title: L("Milestones"))
                ForEach(a.milestones.prefix(6)) { m in
                    Button { router.openProject(m.project.id) } label: {
                        HStack(alignment: .firstTextBaseline, spacing: NX.Space.m) {
                            Text("\(m.daysLeft ?? 0)").font(NX.Font.metricM).foregroundStyle((m.daysLeft ?? 99) <= 7 ? NX.accent : NX.textPrimary)
                                .frame(minWidth: 30, alignment: .trailing)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(m.todo.title).font(NX.Font.body).lineLimit(1)
                                Text("\(m.project.name) · \(m.todo.due.map(NXFormat.day) ?? "")").font(NX.Font.caption).foregroundStyle(NX.textSecondary).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 5).padding(.horizontal, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hoverHighlight(radius: NX.Radius.small)
                    .padding(.horizontal, -6)
                    .accessibilityLabel(L("%@, %@ days left", m.todo.title, m.daysLeft ?? 0))
                }
            }
        }
    }

    @ViewBuilder private func stalled(_ a: ResearchAgenda) -> some View {
        if !a.stalled.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                SectionTitle(title: L("Needs a Push"))
                ForEach(a.stalled.prefix(5)) { s in
                    HStack(spacing: 6) {
                        Button { router.openProject(s.project.id) } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(s.project.name).font(NX.Font.body).lineLimit(1)
                                Text(reason(s.reason)).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Button(L("Put on Hold")) { store.edit(s.project.id) { $0.onHold = true } }.buttonStyle(.quiet)
                    }
                    .padding(.vertical, 5).padding(.horizontal, 6)
                    .hoverHighlight(radius: NX.Radius.small)
                    .padding(.horizontal, -6)
                }
            }
        }
    }

    private func reason(_ r: ResearchAgenda.Stall.Reason) -> String {
        switch r {
        case .quiet(let days): L("No progress for %@ days", days)
        case .noNextStep: L("No next step")
        }
    }
}

/// What is due in the next two weeks: flags for milestones, dots for steps.
private struct TwoWeeks: View {
    var projects: [ResearchProject]
    var now: Date
    @Environment(Router.self) private var router

    var body: some View {
        let c = Calendar.current
        let items = projects.flatMap { p in p.openTodos.compactMap { t in t.due.map { (day: c.startOfDay(for: $0), todo: t, project: p) } } }
        let byDay = Dictionary(grouping: items, by: \.day)
        if items.contains(where: { $0.day >= c.startOfDay(for: now) && $0.day < c.startOfDay(for: now).addingTimeInterval(14 * 86_400) }) {
            DayStrip(days: 14, now: now, markHeight: 14) { day in
                let due = byDay[c.startOfDay(for: day)] ?? []
                HStack(spacing: 3) {
                    ForEach(due.sorted { $0.todo.isMilestone && !$1.todo.isMilestone }.prefix(3), id: \.todo.id) { item in
                        Button { router.openProject(item.project.id) } label: {
                            Group {
                                if item.todo.isMilestone { Image(systemName: "flag.fill").font(.system(size: 10)).foregroundStyle(NX.accent) }
                                else { Circle().fill(NX.data).frame(width: 6, height: 6) }
                            }
                            .frame(minWidth: 10, minHeight: 14).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("\(item.todo.title) · \(item.project.name)")
                        .accessibilityLabel("\(item.todo.title), \(item.project.name)")
                    }
                }
            }
            .padding(.horizontal, NX.Space.s).padding(.vertical, NX.Space.m)
            .background(NX.surface, in: RoundedRectangle(cornerRadius: NX.Radius.card, style: .continuous))
        }
    }
}

/// A running experiment with its progress, and the question that follows once its time is up.
struct RunRow: View {
    var task: ResearchTask
    var now: Date
    var showProject = true
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router

    var body: some View {
        let store = container.workspace.research
        let overdue = task.isPastEstimate(now: now)
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(task.name).font(NX.Font.body).lineLimit(1)
                Spacer(minLength: 4)
                Text(NXFormat.duration(task.runtime(now: now))).font(NX.Font.callout).monospacedDigit().foregroundStyle(NX.textSecondary)
            }
            if let progress = task.estimatedProgress(now: now) { MeterBar(fraction: progress, color: overdue ? NX.warning : NX.data, height: 4) }
            HStack(spacing: 6) {
                Text(caption(overdue)).font(NX.Font.caption).foregroundStyle(NX.textSecondary).lineLimit(1)
                Spacer(minLength: 0)
                if overdue {
                    Button(L("Completed")) { store.setStatus(task.id, .completed); router.research.selection = task.id }.buttonStyle(.quiet(NX.accent))
                    Button(L("Failed")) { store.setStatus(task.id, .failed); router.research.selection = task.id }.buttonStyle(.quiet)
                }
            }
        }
        .padding(.vertical, 6).padding(.horizontal, 6)
        .contentShape(Rectangle())
        .onTapGesture { router.research.selection = task.id }
        .hoverHighlight(radius: NX.Radius.small, selected: router.research.selection == task.id)
        .padding(.horizontal, -6)
        .contextMenu { ExperimentActions(task: task) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { router.research.selection = task.id }
    }

    private func caption(_ overdue: Bool) -> String {
        var parts: [String] = showProject ? [task.project] : []
        if overdue {
            parts.append(L("past its expected time"))
        } else if let expected = task.expectedDuration, let runtime = task.runtime(now: now) {
            parts.append(L("about %@ left", NXFormat.duration(max(60, expected - runtime))))
        }
        if let server = container.workspace.servers.server(task.serverID) { parts.append(server.name) }
        return parts.joined(separator: " · ")
    }
}

/// An experiment on one line with a caption.
struct ExperimentLine: View {
    var task: ResearchTask
    var detail: String
    @Environment(Router.self) private var router

    var body: some View {
        Button { router.research.selection = task.id } label: {
            HStack(spacing: 9) {
                Image(systemName: task.status.symbol).font(.system(size: 13)).foregroundStyle(task.status.tone.color).frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(task.name).font(NX.Font.body).lineLimit(1)
                    Text(detail).font(NX.Font.caption).foregroundStyle(NX.textSecondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 5).padding(.horizontal, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverHighlight(radius: NX.Radius.small, selected: router.research.selection == task.id)
        .padding(.horizontal, -6)
        .contextMenu { ExperimentActions(task: task) }
    }
}

/// First use: one field, nothing to learn.
private struct FirstProject: View {
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router
    @Environment(ToastCenter.self) private var toasts
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: NX.Space.l) {
            VStack(spacing: 6) {
                Text(L("What are you working on?")).font(NX.Font.pageTitle)
                Text(L("Name a project. To-dos, experiments and findings gather around it.")).font(NX.Font.body).foregroundStyle(NX.textSecondary)
            }
            HStack(spacing: 8) {
                TextField(L("Project name"), text: $name).textFieldStyle(.roundedBorder).controlSize(.large).focused($focused).onSubmit(create)
                Button(L("Start"), action: create).buttonStyle(.borderedProminent).controlSize(.large).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .frame(width: 380)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(NX.canvas)
        .takesFocus($focused)
    }

    private func create() {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        do {
            let p = try container.workspace.research.upsert(ResearchProject(name: name, stage: .idea))
            router.research.scope = .project(p.id)
        } catch { toasts.fail(error) }
    }
}
