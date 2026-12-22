import SwiftUI
import NexusCore

/// ⌘N: one line that becomes a to-do, an experiment or a log entry. Dates, "#project" and
/// "name=value" are understood while typing and shown before anything is saved.
struct QuickCapture: View {
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router
    @Environment(ToastCenter.self) private var toasts
    @AppStorage("research.lastProject") private var lastProject = ""
    @State private var text = ""
    @State private var chosen: String?
    @State private var due: Date?
    @State private var started = false
    @FocusState private var focused: Bool

    private var store: ResearchStore { container.workspace.research }
    private var kind: ResearchPageState.Capture { router.research.capture ?? .todo }

    var body: some View {
        let parsed = ResearchCapture(text, projects: store.projects.map(\.name), now: .now)
        ZStack(alignment: .top) {
            Color.black.opacity(0.12).ignoresSafeArea().onTapGesture(perform: close)
            VStack(alignment: .leading, spacing: NX.Space.m) {
                Picker("", selection: Binding(get: { kind }, set: { router.research.capture = $0; focused = true })) {
                    Text(L("To-do")).tag(ResearchPageState.Capture.todo)
                    Text(L("Experiment")).tag(ResearchPageState.Capture.experiment)
                    Text(L("Log entry")).tag(ResearchPageState.Capture.note)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                TextField(prompt, text: $text, axis: .vertical)
                    .textFieldStyle(.plain).font(.system(size: 17)).lineLimit(1...8).focused($focused)
                    .onSubmit { save(parsed) }
                HStack(spacing: 6) {
                    projectMenu(parsed)
                    if kind == .todo {
                        DueButton(date: due ?? parsed.due) { due = $0 }
                            .background(NX.track, in: RoundedRectangle(cornerRadius: NX.Radius.small, style: .continuous))
                    }
                    if kind == .experiment {
                        ForEach(parsed.params.prefix(4)) { TagChip(text: "\($0.name) = \($0.value)") }
                        Toggle(L("Already running"), isOn: $started).toggleStyle(.checkbox).font(NX.Font.callout)
                    }
                    Spacer(minLength: 0)
                    Button(L("Add")) { save(parsed) }.buttonStyle(.borderedProminent).disabled(title(parsed).isEmpty)
                }
            }
            .padding(NX.Space.l)
            .frame(width: 560)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(NX.hairlineStrong))
            .shadow(color: .black.opacity(0.22), radius: 28, y: 10)
            .padding(.top, 90)
        }
        .onAppear {
            text = router.research.captureText
            router.research.captureText = ""
            if case .project(let id) = router.research.scope { chosen = store.project(id)?.name }
        }
        .takesFocus($focused, caretAtEnd: true)
        .onExitCommand(perform: close)
    }

    private var prompt: String {
        switch kind {
        case .todo: L("Rerun the baseline tomorrow #Orion")
        case .experiment: L("Sparse attention lr=3e-4 window=512")
        case .note: L("What did you find out or decide?")
        }
    }

    /// Notes keep their text untouched; "#" and "=" are common in them.
    private func title(_ parsed: ResearchCapture) -> String {
        kind == .note ? text.trimmingCharacters(in: .whitespacesAndNewlines) : parsed.title
    }

    private func project(_ parsed: ResearchCapture) -> String {
        if kind != .note, let typed = parsed.project { return typed }
        if let chosen { return chosen }
        if store.project(named: lastProject) != nil { return lastProject }
        return store.projects.first(where: \.isActive)?.name ?? store.projects.first?.name ?? L("General")
    }

    private func projectMenu(_ parsed: ResearchCapture) -> some View {
        let current = project(parsed), isNew = store.project(named: current) == nil
        return Menu {
            ForEach(store.projects.filter { $0.stage != .done }) { p in Button(p.name) { chosen = p.name } }
        } label: {
            Text(isNew ? L("%@ (new)", current) : current).font(NX.Font.callout)
        }
        .menuStyle(.borderlessButton).tint(NX.textPrimary)
        .fixedSize()
        .padding(.horizontal, 7)
        .frame(height: 24)
        .background(NX.track, in: RoundedRectangle(cornerRadius: NX.Radius.small, style: .continuous))
        .help(L("Project: type # and its name, or choose"))
    }

    private func save(_ parsed: ResearchCapture) {
        let name = title(parsed)
        guard !name.isEmpty else { return }
        do {
            let p = try store.ensureProject(project(parsed))
            var saved = true
            switch kind {
            case .todo: saved = store.addTodo(name, to: p.id, due: due ?? parsed.due)
            case .note: saved = store.addNote(name, to: p.id)
            case .experiment:
                let task = ResearchTask(name: name, project: p.name, status: started ? .running : .planned, startedAt: started ? .now : nil, params: parsed.params.isEmpty ? nil : parsed.params)
                try store.upsert(task)
                router.research.scope = .project(p.id)
                router.research.selection = task.id
            }
            guard saved else { toasts.show(L("That text is too long."), tone: .warning); return }
            lastProject = p.name
            toasts.show(L("Added to %@", p.name))
            close()
        } catch { toasts.fail(error) }
    }

    private func close() { router.research.capture = nil }
}
