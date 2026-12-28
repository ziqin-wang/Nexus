import SwiftUI
import NexusCore

/// What the research page shows; kept while moving between modules.
@MainActor
@Observable
final class ResearchPageState {
    enum Scope: Hashable { case today, experiments, project(UUID) }
    enum Capture: Hashable, CaseIterable { case todo, experiment, note }

    var scope: Scope = .today { didSet { if scope != oldValue { selection = nil } } }
    /// The experiment open in the inspector.
    var selection: UUID?
    /// The quick-capture panel, when open.
    var capture: Capture?
    var captureText = ""
}

struct ResearchView: View {
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router
    @Environment(ToastCenter.self) private var toasts

    private var store: ResearchStore { container.workspace.research }
    private var state: ResearchPageState { router.research }

    var body: some View {
        HStack(spacing: 0) {
            ResearchList().frame(width: 188)
            Rectangle().fill(NX.hairline).frame(width: 1).ignoresSafeArea()
            InspectorLayout(isPresented: store.task(state.selection) != nil, back: { state.selection = nil }) {
                main.unreadableNotice(store.unreadableCopy)
            } detail: {
                if let task = store.task(state.selection) { ExperimentInspector(task: task).id(task.id) }
            }
        }
        .navigationTitle(L("Research Tasks"))
        .toolbar {
            ModeToolbarBadge()
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button(L("Copy this week's report")) { copyReport(days: 7) }
                    Button(L("Copy this month's report")) { copyReport(days: 30) }
                } label: { Label(L("Report"), systemImage: "doc.on.doc") }
                .help(L("Copies progress as Markdown, assembled from what you recorded"))
                .disabled(store.projects.isEmpty)
            }
            ToolbarItem(placement: .primaryAction) {
                Button { state.capture = .todo } label: { Label(L("New"), systemImage: "plus") }
                    .help(L("New to-do, experiment or log entry (⌘N)"))
            }
        }
        .onChange(of: router.newItemRequest) { state.capture = .todo }
    }

    @ViewBuilder private var main: some View {
        switch state.scope {
        case .today: ResearchTodayView()
        case .experiments: AllExperimentsView()
        case .project(let id):
            if let project = store.project(id) { ResearchProjectView(project: project).id(id) } else { ResearchTodayView() }
        }
    }

    private func copyReport(days: Int) {
        var project: ResearchProject?
        if case .project(let id) = state.scope { project = store.project(id) }
        Pasteboard.copy(store.report(project, days: days))
        toasts.show(L("Report copied as Markdown"))
    }
}

// MARK: - List column

private struct ResearchList: View {
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router
    @Environment(ToastCenter.self) private var toasts
    @AppStorage("research.showFinished") private var showFinished = false
    @State private var adding = false
    @State private var newName = ""
    @FocusState private var nameFocused: Bool

    private var store: ResearchStore { container.workspace.research }

    var body: some View {
        let agenda = store.agenda()
        let active = store.projects.filter(\.isActive), held = store.projects.filter { $0.onHold && $0.stage != .done }, finished = store.projects.filter { $0.stage == .done }
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    row(.today, L("Today"), symbol: "sun.max", trailing: agenda.today.isEmpty ? nil : "\(agenda.today.count)")
                    row(.experiments, L("All Experiments"), symbol: "flask", trailing: agenda.running.isEmpty ? nil : "\(agenda.running.count)")
                        .help(LP("%@ experiment running", "%@ experiments running", agenda.running.count))
                    group(L("In Progress"), active)
                    group(L("On Hold"), held)
                    if !finished.isEmpty {
                        Button { showFinished.toggle() } label: {
                            HStack(spacing: 4) {
                                Text(L("Finished")).font(NX.Font.captionMedium)
                                Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).rotationEffect(.degrees(showFinished ? 90 : 0))
                            }
                            .foregroundStyle(NX.textTertiary)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 8).padding(.top, 14).padding(.bottom, 4)
                        if showFinished { ForEach(finished) { projectRow($0) } }
                    }
                }
                .padding(8)
            }
            Group {
                if adding {
                    TextField(L("Project name"), text: $newName)
                        .textFieldStyle(.roundedBorder)
                        .focused($nameFocused)
                        .onSubmit(create)
                        .onExitCommand { adding = false; newName = "" }
                        .takesFocus($nameFocused)
                } else {
                    Button { adding = true } label: {
                        Label(L("New Project"), systemImage: "plus").frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.quiet)
                }
            }
            .padding(8)
        }
        .background(NX.canvas)
    }

    @ViewBuilder private func group(_ title: String, _ projects: [ResearchProject]) -> some View {
        if !projects.isEmpty {
            Text(title).font(NX.Font.captionMedium).foregroundStyle(NX.textTertiary)
                .padding(.horizontal, 8).padding(.top, 14).padding(.bottom, 4)
                .accessibilityAddTraits(.isHeader)
            ForEach(projects) { projectRow($0) }
        }
    }

    private func projectRow(_ p: ResearchProject) -> some View {
        let days = p.isActive ? p.nextMilestone?.daysLeft(now: container.now) : nil
        return row(.project(p.id), p.name, symbol: nil, trailing: days.flatMap { $0 <= 60 ? ($0 < 0 ? L("late") : $0 == 0 ? L("today") : L("%@d", $0)) : nil }, urgent: (days ?? 99) <= 3)
            .help(p.nextMilestone.map { "\($0.title) · \(NXFormat.due($0.due ?? .now))" } ?? p.question)
            .contextMenu { ProjectActions(project: p) }
    }

    private func row(_ scope: ResearchPageState.Scope, _ title: String, symbol: String?, trailing: String?, urgent: Bool = false) -> some View {
        let selected = router.research.scope == scope
        return Button { router.research.scope = scope } label: {
            HStack(spacing: 7) {
                if let symbol { Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(selected ? NX.accent : NX.textSecondary).frame(width: 16) }
                Text(title).font(NX.Font.body).foregroundStyle(selected ? NX.accent : NX.textPrimary).lineLimit(1)
                Spacer(minLength: 4)
                if let trailing { Text(trailing).font(NX.Font.caption).monospacedDigit().foregroundStyle(urgent ? NX.critical : NX.textTertiary).lineLimit(1).fixedSize() }
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverHighlight(radius: NX.Radius.small, selected: selected)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func create() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { adding = false; return }
        do {
            let p = try store.upsert(ResearchProject(name: name, stage: .idea))
            router.research.scope = .project(p.id)
            newName = ""
            adding = false
        } catch { toasts.fail(error) }
    }
}

/// Menu entries that act on a whole project.
struct ProjectActions: View {
    var project: ResearchProject
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router
    @Environment(ToastCenter.self) private var toasts

    var body: some View {
        let store = container.workspace.research
        Button(project.onHold ? L("Resume Project") : L("Put on Hold")) { store.edit(project.id) { $0.onHold.toggle() } }
        Button(L("Copy this week's report")) {
            Pasteboard.copy(store.report(project))
            toasts.show(L("Report copied as Markdown"))
        }
        Divider()
        Button(L("Delete Project"), role: .destructive) {
            guard let removed = store.deleteProject(project.id) else { return }
            if router.research.scope == .project(project.id) { router.research.scope = .today }
            toasts.show(removed.tasks.isEmpty ? L("Deleted “%@”", project.name) : L("Deleted “%@” with %@ experiments", project.name, removed.tasks.count)) {
                store.restore(removed.project, tasks: removed.tasks)
            }
        }
    }
}

// MARK: - Shared pieces

extension ResearchStatus {
    var tone: Tone {
        switch self {
        case .planned, .cancelled: .neutral
        case .queued: .paused
        case .running: .info
        case .paused: .paused
        case .completed: .good
        case .failed: .critical
        }
    }

    var symbol: String {
        switch self {
        case .planned: "circle.dotted"
        case .queued: "clock"
        case .running: "play.circle.fill"
        case .paused: "pause.circle"
        case .completed: "checkmark.circle"
        case .failed: "xmark.circle"
        case .cancelled: "minus.circle"
        }
    }
}

extension ResearchVerdict {
    var symbol: String {
        switch self {
        case .confirmed: "checkmark"
        case .rejected: "xmark"
        case .unclear: "questionmark"
        }
    }
}

/// The date of a to-do. Reads like speech, edits by typing ("周五") or picking.
struct DueButton: View {
    var date: Date?
    var showPlaceholder = true
    var change: (Date?) -> Void
    @State private var open = false
    @State private var typed = ""

    var body: some View {
        let late = date.map { $0 < Calendar.current.startOfDay(for: .now) } ?? false
        Button { open = true } label: {
            if let date {
                Text(NXFormat.due(date)).foregroundStyle(late ? NX.critical : Calendar.current.isDateInToday(date) ? NX.accent : NX.textSecondary)
            } else {
                Image(systemName: "calendar").foregroundStyle(NX.textTertiary)
            }
        }
        .buttonStyle(.quiet)
        .opacity(date == nil && !showPlaceholder ? 0 : 1)
        .help(date.map(NXFormat.fullDay) ?? L("Set a date"))
        .accessibilityLabel(date.map { L("Due %@", NXFormat.due($0)) } ?? L("Set a date"))
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: NX.Space.s) {
                TextField(L("e.g. Friday, Jan 28, in 3 days"), text: $typed)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        guard let found = NaturalDate.extract(typed, now: .now, anywhere: true) else { return }
                        set(found.date)
                    }
                DatePicker("", selection: Binding(get: { date ?? .now }, set: { set($0) }), displayedComponents: .date)
                    .datePickerStyle(.graphical).labelsHidden()
                if date != nil { Button(L("Clear Date")) { set(nil) }.buttonStyle(.quiet) }
            }
            .padding(NX.Space.m)
            .frame(width: 236)
            .panelSurface()
        }
    }

    private func set(_ d: Date?) {
        change(d.map { Calendar.current.startOfDay(for: $0) })
        typed = ""
        open = false
    }
}

/// One thing to do.
struct TodoRow: View {
    var todo: ResearchTodo
    var project: ResearchProject
    var showProject = false
    /// The project goes below the title, for narrow columns.
    var narrow = false
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router
    @Environment(ToastCenter.self) private var toasts
    @State private var hovering = false

    private var store: ResearchStore { container.workspace.research }

    var body: some View {
        HStack(spacing: 8) {
            CheckCircle(isOn: !todo.isOpen, label: todo.title) { toggle() }
            if todo.isMilestone { Image(systemName: "flag.fill").font(.system(size: 9)).foregroundStyle(NX.accent).help(L("Milestone")) }
            VStack(alignment: .leading, spacing: 1) {
                InlineText(placeholder: L("To-do"), value: todo.title) { text in change { $0.title = text } }
                    .strikethrough(!todo.isOpen)
                    .foregroundStyle(todo.isOpen ? NX.textPrimary : NX.textTertiary)
                if showProject && narrow {
                    Button(project.name) { router.openProject(project.id) }.buttonStyle(.plain).font(NX.Font.caption).foregroundStyle(NX.textTertiary).lineLimit(1)
                }
            }
            if showProject && !narrow {
                Button(project.name) { router.openProject(project.id) }.buttonStyle(.quiet).lineLimit(1).fixedSize()
            }
            if todo.isOpen {
                DueButton(date: todo.due, showPlaceholder: hovering) { d in change { $0.due = d } }.fixedSize().frame(minWidth: 62, alignment: .trailing)
            } else if let done = todo.doneAt {
                Text(NXFormat.day(done)).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
            }
        }
        .frame(minHeight: narrow ? 40 : 30)
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
        .hoverHighlight(radius: NX.Radius.small)
        .padding(.horizontal, -6)
        .onHover { hovering = $0 }
        .contextMenu {
            Button(todo.isMilestone ? L("Not a Milestone") : L("Mark as Milestone")) { change { $0.isMilestone.toggle() } }
            Button(L("Delete"), role: .destructive, action: remove)
        }
    }

    @discardableResult
    private func change(_ edit: (inout ResearchTodo) -> Void) -> Bool {
        store.edit(project.id) { p in
            if let i = p.todos.firstIndex(where: { $0.id == todo.id }) { edit(&p.todos[i]) }
        }
    }

    private func toggle() {
        let wasOpen = todo.isOpen
        withAnimation(.smooth(duration: 0.25)) { store.toggleTodo(todo.id, in: project.id) }
        if wasOpen { toasts.show(L("Done: %@", todo.title)) { [id = todo.id, pid = project.id, store] in store.toggleTodo(id, in: pid) } }
    }

    private func remove() {
        let removed = todo, pid = project.id
        store.edit(pid) { p in p.todos.removeAll { $0.id == removed.id } }
        toasts.show(L("Deleted “%@”", removed.title)) { [store] in store.edit(pid) { $0.todos.append(removed) } }
    }
}

/// Menu entries shared by every place that lists experiments.
struct ExperimentActions: View {
    var task: ResearchTask
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router
    @Environment(ToastCenter.self) private var toasts

    var body: some View {
        let store = container.workspace.research
        Menu(L("Set Status")) {
            ForEach(ResearchStatus.allCases, id: \.self) { s in Button(s.title) { store.setStatus(task.id, s) } }
        }
        Button(L("Duplicate as New Run")) {
            if let copy = store.duplicate(task.id) { router.research.selection = copy.id }
        }
        if let project = store.project(named: task.project) {
            Button(project.baselineID == task.id ? L("No Longer the Baseline") : L("Use as Baseline")) {
                store.edit(project.id) { $0.baselineID = $0.baselineID == task.id ? nil : task.id }
            }
        }
        Divider()
        Button(L("Delete"), role: .destructive) {
            guard let removed = store.delete(task.id) else { return }
            if router.research.selection == task.id { router.research.selection = nil }
            toasts.show(L("Deleted “%@”", removed.name)) { try? store.upsert(removed) }
        }
    }
}
