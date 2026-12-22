import SwiftUI
import NexusCore

/// One project from question to result: where it stands, what comes next, what was tried and learned.
struct ResearchProjectView: View {
    var project: ResearchProject
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router
    @Environment(ToastCenter.self) private var toasts
    @AppStorage("research.experimentView") private var layout = ExperimentLayout.table
    @State private var showDone = false

    private var store: ResearchStore { container.workspace.research }

    var body: some View {
        let tasks = store.tasks(in: project)
        Page(maxWidth: 980, spacing: 28) {
            header
            road
            nextSteps
            experiments(tasks)
            ResearchLogSection(project: project, tasks: tasks)
            links
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: NX.Space.m) {
            HStack(alignment: .top, spacing: NX.Space.l) {
                VStack(alignment: .leading, spacing: 2) {
                    InlineText(placeholder: L("Project name"), value: project.name, font: NX.Font.pageTitle) { text in
                        if store.edit(project.id, { $0.name = text }) { return true }
                        toasts.show(L("That name is empty or already taken."), tone: .warning)
                        return false
                    }
                    InlineText(placeholder: L("Which question should it answer?"), value: project.question, font: NX.Font.body, multiline: true) { text in
                        store.edit(project.id) { $0.question = text }
                    }
                    .foregroundStyle(NX.textSecondary)
                }
                Spacer(minLength: 0)
                countdown
                Menu { ProjectActions(project: project) } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).tint(NX.textSecondary).menuIndicator(.hidden).fixedSize()
                    .padding(.top, 6)
                    .accessibilityLabel(L("Project actions"))
            }
            HStack(spacing: NX.Space.m) {
                StageControl(stage: project.stage) { s in store.edit(project.id) { $0.stage = s; if s == .done { $0.onHold = false } } }
                if project.onHold {
                    Button(L("On hold · resume")) { store.edit(project.id) { $0.onHold = false } }.buttonStyle(.quiet(NX.accent))
                }
            }
        }
    }

    @ViewBuilder private var countdown: some View {
        if project.isActive, let m = project.nextMilestone, let days = m.daysLeft(now: container.now) {
            VStack(alignment: .trailing, spacing: 0) {
                Text(days < 0 ? L("%@ days late", -days) : days == 0 ? L("Today") : LP("%@ day", "%@ days", days))
                    .font(NX.Font.metricM).foregroundStyle(days < 0 ? NX.critical : days <= 7 ? NX.accent : NX.textPrimary)
                Text(days > 0 ? L("until %@", m.title) : m.title).font(NX.Font.caption).foregroundStyle(NX.textSecondary).lineLimit(1)
            }
            .fixedSize()
            .padding(.top, 2)
        }
    }

    /// Milestones on a line, once there is more than the countdown can say.
    @ViewBuilder private var road: some View {
        let now = container.now
        let stops = project.todos.filter(\.isMilestone).compactMap { t in
            t.due.map { MilestoneLine.Stop(id: t.id, title: t.title, date: $0, reached: !t.isOpen) }
        }.sorted { $0.date < $1.date }
        let open = stops.filter { !$0.reached }.prefix(3), recent = stops.last { $0.reached }
        if project.isActive, !open.isEmpty {
            let shown = (recent.map { [$0] } ?? []) + open
            let since = max(project.createdAt, now.addingTimeInterval(-60 * 86_400))
            MilestoneLine(start: min(since, shown.first?.date ?? since, now.addingTimeInterval(-3 * 86_400)), stops: shown, now: now)
        }
    }

    // MARK: Next steps

    private var nextSteps: some View {
        let done = project.todos.filter { !$0.isOpen }.sorted { ($0.doneAt ?? .distantPast) > ($1.doneAt ?? .distantPast) }
        return VStack(alignment: .leading, spacing: 2) {
            SectionTitle(title: L("Next Steps")) {
                if !done.isEmpty {
                    Button(showDone ? L("Hide Done") : L("%@ done", done.count)) { withAnimation(.smooth(duration: 0.2)) { showDone.toggle() } }.buttonStyle(.quiet)
                }
            }
            ForEach(project.openTodos) { TodoRow(todo: $0, project: project) }
            AddTodoField { title, due in store.addTodo(title, to: project.id, due: due) }
            if showDone { ForEach(done.prefix(50)) { TodoRow(todo: $0, project: project) } }
        }
    }

    // MARK: Experiments

    private func experiments(_ tasks: [ResearchTask]) -> some View {
        let comparison = store.comparison(project)
        return VStack(alignment: .leading, spacing: NX.Space.s) {
            SectionTitle(title: L("Experiments"), detail: tasks.isEmpty ? nil : "\(tasks.count)") {
                if !comparison.metrics.isEmpty, layout == .table { GoalMenu(project: project, comparison: comparison) }
                if tasks.count > 1 { LayoutPicker(layout: $layout) }
                Button { router.research.capture = .experiment } label: { Image(systemName: "plus") }
                    .buttonStyle(.quiet).help(L("New experiment")).accessibilityLabel(L("New experiment"))
            }
            if tasks.isEmpty {
                HStack(spacing: 4) {
                    Text(L("Nothing tried yet.")).foregroundStyle(NX.textSecondary)
                    Button(L("Plan an experiment")) { router.research.capture = .experiment }.buttonStyle(.quiet(NX.accent))
                }
                .font(NX.Font.body)
            } else {
                ExperimentCollection(tasks: tasks, comparison: comparison, layout: tasks.count > 1 ? layout : .table)
            }
        }
    }

    // MARK: Links

    private var links: some View {
        VStack(alignment: .leading, spacing: NX.Space.s) {
            SectionTitle(title: L("Links and Files"))
            FlowLayout(spacing: 6, lineSpacing: 6) {
                ForEach(project.links) { link in
                    Button { open(link) } label: {
                        Label(link.title, systemImage: link.isWeb ? "link" : "folder").lineLimit(1)
                    }
                    .buttonStyle(.quiet(NX.textPrimary))
                    .background(NX.surface, in: RoundedRectangle(cornerRadius: NX.Radius.small, style: .continuous))
                    .help(link.target)
                    .contextMenu {
                        Button(L("Copy")) { Pasteboard.copy(link.target) }
                        Button(L("Delete"), role: .destructive) {
                            store.edit(project.id) { p in p.links.removeAll { $0.id == link.id } }
                            toasts.show(L("Deleted “%@”", link.title)) { [store, id = project.id] in store.edit(id) { $0.links.append(link) } }
                        }
                    }
                }
                AddLinkButton { link in store.edit(project.id) { $0.links.append(link) } }
            }
        }
    }

    /// Web pages open in the browser; files are only shown in Finder, never executed.
    private func open(_ link: ResearchLink) {
        if link.isWeb, let url = URL(string: link.target) { NSWorkspace.shared.open(url); return }
        let url = URL(fileURLWithPath: link.target)
        guard FileManager.default.fileExists(atPath: url.path) else { toasts.show(L("The file is no longer there."), tone: .warning); return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}

/// The five stages as one line; the current one is spelled out by weight and colour.
private struct StageControl: View {
    var stage: ResearchStage
    var change: (ResearchStage) -> Void

    var body: some View {
        let current = ResearchStage.allCases.firstIndex(of: stage) ?? 0
        HStack(spacing: 2) {
            ForEach(Array(ResearchStage.allCases.enumerated()), id: \.element) { i, s in
                if i > 0 { Rectangle().fill(i <= current ? NX.accent.opacity(0.5) : NX.hairlineStrong).frame(width: 14, height: 1) }
                Button { withAnimation(.smooth(duration: 0.2)) { change(s) } } label: {
                    Text(s.title).fontWeight(i == current ? .semibold : .regular)
                }
                .buttonStyle(.quiet(i == current ? NX.accent : i < current ? NX.textPrimary : NX.textSecondary))
                .accessibilityAddTraits(i == current ? .isSelected : [])
            }
        }
        .padding(.leading, -7)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Stage"))
    }
}

/// Type a step, a date in words if there is one, and press Return.
private struct AddTodoField: View {
    var add: (String, Date?) -> Bool
    @State private var text = ""

    var body: some View {
        let parsed = ResearchCapture(text, now: .now)
        HStack(spacing: 8) {
            Image(systemName: "plus").font(.system(size: 11, weight: .medium)).foregroundStyle(NX.textTertiary).frame(width: 20)
            TextField(L("Add a step, e.g. “Draft the abstract Friday”"), text: $text)
                .textFieldStyle(.plain).font(NX.Font.body)
                .onSubmit { if !parsed.title.isEmpty, add(parsed.title, parsed.due) { text = "" } }
            if let due = parsed.due { Text(NXFormat.due(due)).font(NX.Font.callout).foregroundStyle(NX.accent) }
        }
        .frame(minHeight: 30)
    }
}

private struct AddLinkButton: View {
    var add: (ResearchLink) -> Void
    @State private var open = false
    @State private var target = ""
    @State private var title = ""
    @State private var error: String?

    var body: some View {
        Button { open = true } label: { Label(L("Add Link or File"), systemImage: "plus") }
            .buttonStyle(.quiet)
            .popover(isPresented: $open, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: NX.Space.s) {
                    HStack {
                        TextField(L("Web address or file path"), text: $target).onSubmit(save)
                        Button(L("Choose…")) { if let url = FilePanels.chooseFile(title: L("Choose a file")) { target = url.path } }
                    }
                    TextField(L("Title (optional)"), text: $title).onSubmit(save)
                    HStack {
                        if let error { Text(error).font(NX.Font.caption).foregroundStyle(NX.critical) }
                        Spacer()
                        Button(L("Add"), action: save).buttonStyle(.borderedProminent).disabled(target.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                .textFieldStyle(.roundedBorder)
                .padding(NX.Space.m)
                .frame(width: 340)
                .panelSurface()
            }
    }

    private func save() {
        do {
            add(try ResearchLink.make(target, title: title))
            target = ""; title = ""; error = nil; open = false
        } catch { self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
    }
}

// MARK: - Log

/// What happened, newest first. Finished experiments and reached milestones write themselves in.
private struct ResearchLogSection: View {
    var project: ResearchProject
    var tasks: [ResearchTask]
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router
    @Environment(ToastCenter.self) private var toasts
    @State private var text = ""
    @State private var limit = 12

    private var store: ResearchStore { container.workspace.research }

    var body: some View {
        let entries = ResearchLogEntry.log(project, tasks: tasks)
        VStack(alignment: .leading, spacing: NX.Space.s) {
            SectionTitle(title: L("Log"))
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                TextField(L("Write down a finding, a decision, an idea…"), text: $text, axis: .vertical)
                    .textFieldStyle(.plain).font(NX.Font.body).lineLimit(1...8)
                    .onSubmit { add(key: false) }
                if !text.isEmpty {
                    Button { add(key: true) } label: { Image(systemName: "star") }.buttonStyle(.quiet).help(L("Save as a key finding"))
                    Button(L("Add")) { add(key: false) }.buttonStyle(.quiet(NX.accent))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(NX.surface, in: RoundedRectangle(cornerRadius: NX.Radius.medium, style: .continuous))
            VStack(alignment: .leading, spacing: 0) {
                ForEach(entries.prefix(limit)) { entry in row(entry) }
            }
            if entries.count > limit {
                Button(L("Show %@ more", entries.count - limit)) { limit += 50 }.buttonStyle(.quiet)
            }
        }
    }

    private func add(key: Bool) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if store.addNote(text, to: project.id, key: key) { text = "" }
    }

    @ViewBuilder private func row(_ entry: ResearchLogEntry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: NX.Space.m) {
            Text(NXFormat.day(entry.date)).font(NX.Font.caption).monospacedDigit().foregroundStyle(NX.textTertiary).frame(width: 58, alignment: .leading)
            switch entry {
            case .note(let n):
                NoteBody(note: n, project: project)
            case .experiment(let t):
                Button { router.research.selection = t.id } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: t.status.symbol).font(.system(size: 11)).foregroundStyle(t.status.tone.color)
                        (Text(t.name) + Text(outcome(t)).foregroundStyle(NX.textSecondary)).font(NX.Font.body).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            case .milestone(let m):
                Label { Text(m.title).font(NX.Font.bodyMedium) } icon: { Image(systemName: "flag.fill").font(.system(size: 10)).foregroundStyle(NX.accent) }
                Spacer(minLength: 0)
            }
        }
        .padding(.vertical, 6)
    }

    private func outcome(_ t: ResearchTask) -> String {
        let said = [t.verdict?.title, t.resultSummary.isEmpty ? nil : t.resultSummary].compactMap { $0 }.joined(separator: " · ")
        return "  " + (said.isEmpty ? (t.needsAnalysis ? L("no conclusion yet") : t.status.title) : said)
    }
}

private struct NoteBody: View {
    var note: ResearchNote
    var project: ResearchProject
    @Environment(AppContainer.self) private var container
    @Environment(ToastCenter.self) private var toasts
    @State private var hovering = false

    var body: some View {
        let store = container.workspace.research
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            InlineText(placeholder: L("Note"), value: note.text, font: note.isKey ? NX.Font.bodyMedium : NX.Font.body, multiline: true) { text in
                edit { $0.text = text }
            }
            Button { edit { $0.isKey.toggle() } } label: { Image(systemName: note.isKey ? "star.fill" : "star") }
                .buttonStyle(.quiet(note.isKey ? NX.accent : NX.textSecondary))
                .opacity(note.isKey || hovering ? 1 : 0)
                .help(note.isKey ? L("Key finding: leads the report") : L("Mark as a key finding"))
                .accessibilityLabel(L("Key finding"))
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu {
            Button(L("Copy")) { Pasteboard.copy(note.text) }
            Button(L("Delete"), role: .destructive) {
                let removed = note, id = project.id
                store.edit(id) { p in p.notes.removeAll { $0.id == removed.id } }
                toasts.show(L("Entry deleted")) { store.edit(id) { $0.notes.append(removed) } }
            }
        }
    }

    private func edit(_ change: (inout ResearchNote) -> Void) -> Bool {
        container.workspace.research.edit(project.id) { p in
            if let i = p.notes.firstIndex(where: { $0.id == note.id }) { change(&p.notes[i]) }
        }
    }

    private func edit(_ change: (inout ResearchNote) -> Void) { _ = edit(change) as Bool }
}
