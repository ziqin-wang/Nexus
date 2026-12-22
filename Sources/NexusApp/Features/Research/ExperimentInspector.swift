import SwiftUI
import NexusCore

/// Everything about one experiment, edited in place and saved as it changes.
struct ExperimentInspector: View {
    var task: ResearchTask
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router
    @Environment(ToastCenter.self) private var toasts
    @State private var showDetails = false
    @State private var log: LogTail?

    struct LogTail: Identifiable { var id = UUID(); var title: String; var text: String }

    private var store: ResearchStore { container.workspace.research }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                if task.status.isFinished { conclusion }
                field(L("Purpose"), L("What should this find out?"), task.purpose ?? "") { $0.purpose = $1 }
                PairsEditor(title: L("Parameters"), prompt: "lr=3e-4  layers=12", pairs: task.params ?? []) { list in save { $0.params = list } }
                PairsEditor(title: L("Results"), prompt: "acc=0.91  loss=0.30", pairs: task.metrics, delta: delta) { list in save { $0.metrics = list } }
                field(L("Notes"), L("Anything worth remembering"), task.notes) { $0.notes = $1 }
                details
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 18)
        }
        .scrollContentBackground(.hidden)
        .sheet(item: $log) { LogTailView(tail: $0) }
    }

    @discardableResult
    private func save(_ change: (inout ResearchTask) -> Void) -> Bool {
        guard var t = store.task(task.id) else { return false }
        change(&t)
        do { try store.upsert(t); return true } catch { toasts.fail(error); return false }
    }

    private func delta(_ name: String) -> ResearchComparison.Delta? {
        store.project(named: task.project).flatMap { store.comparison($0).delta(task, metric: name) }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: NX.Space.s) {
            HStack(alignment: .firstTextBaseline) {
                InlineText(placeholder: L("Name"), value: task.name, font: NX.Font.sectionTitle, multiline: true) { text in save { $0.name = text } }
                Menu { ExperimentActions(task: task) } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).tint(NX.textSecondary).menuIndicator(.hidden).fixedSize().accessibilityLabel(L("Actions"))
                InspectorCloseButton { router.research.selection = nil }
            }
            HStack(spacing: 6) {
                Menu {
                    ForEach(ResearchStatus.allCases, id: \.self) { s in
                        Button { store.setStatus(task.id, s) } label: { Label(s.title, systemImage: s.symbol) }
                    }
                } label: { StatusPill(tone: task.status.tone, text: task.status.title, symbol: task.status.symbol) }
                    .valueMenu().accessibilityLabel(L("Status"))
                if let runtime = task.runtime(now: .now) {
                    TimelineView(.periodic(from: .now, by: 30)) { ctx in
                        Text(NXFormat.duration(task.status.isFinished ? runtime : task.runtime(now: ctx.date))).font(NX.Font.callout).monospacedDigit().foregroundStyle(NX.textSecondary)
                    }
                }
            }
            primaryActions.padding(.top, NX.Space.xs)
            if task.status == .running { liveLoad }
        }
    }

    /// The one or two things that can sensibly happen next.
    @ViewBuilder private var primaryActions: some View {
        HStack(spacing: 8) {
            switch task.status {
            case .planned, .queued:
                Button(L("Mark as Started")) { store.setStatus(task.id, .running) }.buttonStyle(.borderedProminent)
                if task.status == .planned { Button(L("Queue")) { store.setStatus(task.id, .queued) } }
            case .running:
                Button(L("Completed")) { store.setStatus(task.id, .completed) }.buttonStyle(.borderedProminent)
                Button(L("Failed")) { store.setStatus(task.id, .failed) }
                Button(L("Pause")) { store.setStatus(task.id, .paused) }
            case .paused:
                Button(L("Continue")) { store.setStatus(task.id, .running) }.buttonStyle(.borderedProminent)
                Button(L("Give Up")) { store.setStatus(task.id, .cancelled) }
            case .completed, .failed, .cancelled:
                Button(L("Next Run")) { if let copy = store.duplicate(task.id) { router.research.selection = copy.id } }
                    .help(L("Copies the setup into a new planned experiment"))
            }
        }
        .controlSize(.regular)
    }

    /// Load of the GPUs it runs on, when its server is being monitored.
    @ViewBuilder private var liveLoad: some View {
        if let id = task.serverID, let rt = container.workspace.servers.runtime[id], rt.state.isOnline, let snap = rt.latest {
            let gpus = snap.gpus.filter { task.gpuIndices.contains($0.index) }
            if !gpus.isEmpty {
                HStack(spacing: NX.Space.m) {
                    ForEach(gpus.prefix(4)) { g in
                        VStack(alignment: .leading, spacing: 3) {
                            Text("GPU \(g.index) · \(NXFormat.percent(g.utilization.map { $0 / 100 }))").font(NX.Font.caption).monospacedDigit().foregroundStyle(NX.textSecondary).lineLimit(1)
                            MeterBar(fraction: g.utilization.map { $0 / 100 }, height: 3)
                        }
                    }
                }
                .padding(.top, 4)
            }
        }
    }

    // MARK: Conclusion

    private var conclusion: some View {
        VStack(alignment: .leading, spacing: NX.Space.s) {
            HStack(spacing: 6) {
                Text(L("Conclusion")).font(NX.Font.captionMedium).foregroundStyle(NX.textSecondary)
                Spacer()
                ForEach(ResearchVerdict.allCases, id: \.self) { v in
                    Button { save { $0.verdict = $0.verdict == v ? nil : v } } label: {
                        Label(v.title, systemImage: v.symbol).labelStyle(.titleOnly)
                    }
                    .buttonStyle(.quiet(task.verdict == v ? NX.accent : NX.textSecondary))
                    .background(task.verdict == v ? NX.selection : .clear, in: RoundedRectangle(cornerRadius: NX.Radius.small, style: .continuous))
                    .accessibilityAddTraits(task.verdict == v ? .isSelected : [])
                }
            }
            InlineText(placeholder: L("What did it show? One sentence is enough."), value: task.resultSummary, multiline: true) { text in save { $0.resultSummary = text } }
        }
        .padding(NX.Space.m)
        .background(NX.surface, in: RoundedRectangle(cornerRadius: NX.Radius.medium, style: .continuous))
    }

    private func field(_ title: String, _ placeholder: String, _ value: String, _ set: @escaping (inout ResearchTask, String) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(NX.Font.captionMedium).foregroundStyle(NX.textSecondary)
            InlineText(placeholder: placeholder, value: value, multiline: true) { text in save { set(&$0, text) } }
        }
    }

    // MARK: Details

    private var details: some View {
        let servers = container.workspace.servers
        return VStack(alignment: .leading, spacing: 2) {
            PropertyRow(L("Project")) {
                Menu(task.project) { ForEach(store.projects) { p in Button(p.name) { save { $0.project = p.name } } } }.valueMenu()
            }
            PropertyRow(L("Server")) {
                HStack(spacing: 8) {
                    Menu(servers.server(task.serverID)?.name ?? L("None")) {
                        Button(L("None")) { save { $0.serverID = nil } }
                        ForEach(servers.servers) { s in Button(s.name) { save { $0.serverID = s.id } } }
                    }
                    .valueMenu()
                    if task.serverID != nil {
                        InlineText(placeholder: L("GPUs, e.g. 0,1"), value: task.gpuIndices.map(String.init).joined(separator: ", "), font: NX.Font.callout) { text in
                            save { $0.gpuIndices = text.split(whereSeparator: { ",， 、".contains($0) }).compactMap { Int($0) } }
                        }
                    }
                }
            }
            PropertyRow(L("Expected")) {
                InlineText(placeholder: L("hours"), value: task.expectedDuration.map { NXFormat.number($0 / 3_600) } ?? "", font: NX.Font.callout) { text in
                    let number = text.filter { $0.isNumber || $0 == "." }
                    save { $0.expectedDuration = Double(number).flatMap { $0 > 0 ? $0 * 3_600 : nil } }
                    return true
                }
            }
            if showDetails || task.startedAt != nil { dateRow(L("Started"), task.startedAt) { $0.startedAt = $1 } }
            if showDetails || task.endedAt != nil { dateRow(L("Ended"), task.endedAt) { $0.endedAt = $1 } }
            if showDetails || !task.tags.isEmpty {
                PropertyRow(L("Tags")) {
                    InlineText(placeholder: L("comma separated"), value: task.tags.joined(separator: ", "), font: NX.Font.callout) { text in
                        do {
                            let tags = try InputValidator.tags(fromCommaSeparated: text.replacingOccurrences(of: "，", with: ","))
                            return save { $0.tags = tags }
                        } catch { toasts.fail(error); return false }
                    }
                }
            }
            if showDetails || task.logSource != .none { logRow }
            if !showDetails { Button(L("More Details")) { showDetails = true }.buttonStyle(.quiet).padding(.leading, -7) }
        }
    }

    private func dateRow(_ label: String, _ date: Date?, _ set: @escaping (inout ResearchTask, Date?) -> Void) -> some View {
        PropertyRow(label) {
            if let date {
                DatePicker("", selection: Binding(get: { date }, set: { d in save { set(&$0, d) } })).labelsHidden().datePickerStyle(.field).controlSize(.small).fixedSize()
            } else {
                Button(L("Set")) { save { set(&$0, .now) } }.buttonStyle(.quiet).padding(.leading, -7)
            }
        }
    }

    private var logRow: some View {
        PropertyRow(L("Log file")) {
            HStack(spacing: 2) {
                switch task.logSource {
                case .none:
                    Button(L("Choose…")) { if let url = FilePanels.chooseFile(title: L("Choose a log file")) { save { $0.logSource = .localFile(path: url.path) } } }.buttonStyle(.quiet).padding(.leading, -7)
                    Button(L("Remote path")) { save { $0.logSource = .remoteReference("/") } }.buttonStyle(.quiet).help(L("Stored as a reference; NEXUS does not fetch it."))
                case .localFile(let path):
                    Button((path as NSString).lastPathComponent) { Task { await showTail(path) } }.buttonStyle(.quiet(NX.accent)).padding(.leading, -7).lineLimit(1).help(L("Show Last 64 KB"))
                    clearLog
                case .remoteReference(let ref):
                    InlineText(placeholder: "/data/runs/exp/train.log", value: ref, font: NX.Font.monoSmall) { text in save { $0.logSource = text.isEmpty ? .none : .remoteReference(text) } }
                        .help(L("Stored as a reference; NEXUS does not fetch it."))
                    Button { Pasteboard.copy(ref); toasts.show(L("Copied")) } label: { Image(systemName: "doc.on.doc") }.buttonStyle(.quiet).accessibilityLabel(L("Copy"))
                    clearLog
                }
            }
        }
    }

    private var clearLog: some View {
        Button { save { $0.logSource = .none } } label: { Image(systemName: "xmark").font(.system(size: 9)) }.buttonStyle(.quiet).accessibilityLabel(L("Remove"))
    }

    private func showTail(_ path: String) async {
        switch await ResearchStore.readLogTail(path: path) {
        case .success(let text): log = LogTail(title: (path as NSString).lastPathComponent, text: text.isEmpty ? L("(empty file)") : text)
        case .failure(let error): toasts.fail(error)
        }
    }
}

private struct LogTailView: View {
    var tail: ExperimentInspector.LogTail
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(tail.title).font(NX.Font.cardTitle)
                Spacer()
                Button(L("Done")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(NX.Space.m)
            Divider()
            ScrollView {
                Text(tail.text).font(NX.Font.monoSmall).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(NX.Space.m)
            }
            .defaultScrollAnchor(.bottom)
        }
        .frame(width: 720, height: 480)
    }
}

/// Name/value pairs. New ones are typed or pasted into the last line in any common format.
struct PairsEditor: View {
    var title: String
    var prompt: String
    var pairs: [ResearchMetric]
    var delta: (String) -> ResearchComparison.Delta? = { _ in nil }
    var save: ([ResearchMetric]) -> Bool
    @State private var text = ""
    @State private var hovered: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(NX.Font.captionMedium).foregroundStyle(NX.textSecondary)
            ForEach(pairs) { pair in
                HStack(alignment: .firstTextBaseline, spacing: NX.Space.m) {
                    Text(pair.name).font(NX.Font.callout).foregroundStyle(NX.textSecondary).lineLimit(1).frame(width: 110, alignment: .leading).help(pair.name)
                    InlineText(placeholder: L("Value"), value: pair.value, font: NX.Font.callout) { new in
                        let value = String(new.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
                        return save(value.isEmpty ? pairs.filter { $0.name != pair.name } : pairs.map { $0.name == pair.name ? ResearchMetric(name: $0.name, value: value) : $0 })
                    }
                    .monospacedDigit()
                    if let d = delta(pair.name), let r = d.relative {
                        Text(NXFormat.signedPercent(r)).font(NX.Font.caption).monospacedDigit().foregroundStyle(d.better == true ? NX.goodText : NX.textTertiary).help(L("Compared with the baseline"))
                    }
                    Button { _ = save(pairs.filter { $0.name != pair.name }) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .medium)).foregroundStyle(NX.textTertiary) }
                        .buttonStyle(.plain).opacity(hovered == pair.name ? 1 : 0).accessibilityLabel(L("Remove %@", pair.name))
                }
                .frame(minHeight: 24)
                .contentShape(Rectangle())
                .onHover { hovered = $0 ? pair.name : (hovered == pair.name ? nil : hovered) }
            }
            TextField(prompt, text: $text, axis: .vertical)
                .textFieldStyle(.plain).font(NX.Font.callout).lineLimit(1...6).focused($focused)
                .frame(minHeight: 24)
                .onSubmit(add)
                .onChange(of: focused) { _, now in if !now { add() } }
                .help(L("Type or paste name=value pairs, a list or JSON, then press Return"))
        }
    }

    private func add() {
        // Spaces separate pairs only when every word is one: "lr=3e-4 layers=12".
        let words = text.split(separator: " ")
        let source = words.count > 1 && words.allSatisfy { $0.contains("=") } ? words.joined(separator: "\n") : text
        let new = ResearchText.pairs(source)
        guard !new.isEmpty else { return }
        var merged = pairs
        for p in new { if let i = merged.firstIndex(where: { $0.name == p.name }) { merged[i] = p } else { merged.append(p) } }
        if save(merged) { text = "" }
    }
}
