import SwiftUI
import Charts
import NexusCore

enum ManualUsageMetric: String, CaseIterable, Identifiable {
    case tokens = "Tokens", requests = "Requests", minutes = "Minutes"
    var id: String { rawValue }
}

enum UsageTab: String, CaseIterable, Identifiable {
    case overview, calls, prices, quality, manual
    var id: String { rawValue }
    var title: String {
        switch self {
        case .overview: L("Overview")
        case .calls: L("Calls")
        case .prices: L("Prices")
        case .quality: L("Quality")
        case .manual: L("Manual")
        }
    }
}

/// AI usage: automatic statistics from local logs in four tabs, manual records and quotas in a fifth.
struct AIUsageView: View {
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router
    @Environment(ToastCenter.self) private var toasts
    @AppStorage("usage.tab") private var tab: UsageTab = .overview
    @AppStorage("usage.range") private var range: UsageRange = .week
    @State private var source: LocalSource?
    @State private var editingRecord: AIUsageRecord?
    @State private var editingQuota: AIQuota?
    @State private var showHelp = false

    private var usage: LocalUsageStore { container.usage }
    private var manual: AIUsageStore { container.workspace.ai }

    var body: some View {
        Page(maxWidth: 980, spacing: 28) {
            switch tab {
            case .overview where usage.hasStatistics:
                UsageOverview(store: usage, prices: container.prices, range: $range, source: $source) { tab = $0 }
            case .calls where usage.hasStatistics:
                UsageNotices(store: usage, prices: container.prices) { tab = $0 }
                UsageCalls(store: usage)
            case .prices where usage.hasStatistics:
                UsageNotices(store: usage, prices: container.prices) { tab = $0 }
                UsagePrices(store: usage, prices: container.prices)
            case .overview, .calls, .prices:
                UsageAuthorizationCard(store: usage)
            case .quality:
                UsageQuality(store: usage)
            case .manual:
                ManualUsageView(editRecord: { editingRecord = $0 }, addRecord: addRecord, editQuota: { editingQuota = $0 }, addQuota: addQuota, importCSV: importCSV)
            }
        }
        .id(tab)  // every tab starts at its top
        .navigationTitle(L("AI Usage"))
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker(L("View"), selection: $tab) { ForEach(UsageTab.allCases) { Text($0.title).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden()
            }
            ToolbarItemGroup(placement: .primaryAction) {
                if tab == .manual {
                    Menu {
                        Button(L("Add Quota…"), action: addQuota)
                        Button(L("Import CSV…"), action: importCSV)
                    } label: { Label(L("More"), systemImage: "ellipsis") }
                        .menuIndicator(.hidden)
                    Button(action: addRecord) { Label(L("Add Record"), systemImage: "plus") }.help(L("Add Record"))
                } else if usage.busy {
                    ProgressView().controlSize(.small)
                    Button { usage.cancel() } label: { Label(L("Cancel"), systemImage: "xmark") }.help(L("Cancel"))
                } else if usage.enabled {
                    Button { usage.refresh() } label: { Label(L("Refresh"), systemImage: "arrow.clockwise") }.help(L("Catch up now"))
                }
                Button { showHelp = true } label: { Label(L("Help documentation"), systemImage: "questionmark.circle") }
                    .help(L("Help documentation"))
            }
        }
        .sheet(item: $editingRecord) { r in AIRecordEditor(record: r, isNew: !manual.records.contains { $0.id == r.id }) }
        .sheet(item: $editingQuota) { q in AIQuotaEditor(quota: q, isNew: !manual.quotas.contains { $0.id == q.id }) }
        .sheet(isPresented: $showHelp) { AIUsageHelpView() }
        .onChange(of: router.newItemRequest) {
            tab = .manual
            addRecord()
        }
        .onChange(of: router.refreshRequest) { usage.refresh() }
    }

    private func addRecord() { editingRecord = AIUsageRecord(tool: manual.tools.first ?? "", date: .now, provenance: .manualEntry) }
    private func addQuota() { editingQuota = AIQuota(tool: manual.tools.first ?? "", label: "", provenance: .manualEntry) }

    private func importCSV() {
        guard let url = FilePanels.chooseFile(title: L("Import usage CSV"), allowedExtensions: ["csv", "txt"]),
              let data = try? Data(contentsOf: url), data.count < 10_000_000 else { return }
        let (ok, skipped) = manual.importCSV(String(decoding: data, as: UTF8.self))
        toasts.show(L("Imported %@ records, skipped %@", ok, skipped), tone: ok > 0 ? .good : .warning)
    }
}

/// Manual and imported records and quotas. Totals stay separate from the automatic statistics.
struct ManualUsageView: View {
    var editRecord: (AIUsageRecord) -> Void
    var addRecord: () -> Void
    var editQuota: (AIQuota) -> Void
    var addQuota: () -> Void
    var importCSV: () -> Void
    @Environment(AppContainer.self) private var container
    @State private var metric: ManualUsageMetric = .tokens
    @State private var weekly = false
    @State private var hovered: Date?
    @State private var selection = Set<UUID>()

    private var store: AIUsageStore { container.workspace.ai }

    var body: some View {
        if store.records.isEmpty && store.quotas.isEmpty {
            EmptyStateView(
                symbol: "square.and.pencil", title: L("No manual records"),
                message: L("Entries you type in or import from CSV, and quotas you know, appear here. They never add to the automatic statistics or count as official remaining quota.")) {
                HStack(spacing: NX.Space.s) {
                    Button(L("Add Record"), action: addRecord).buttonStyle(.borderedProminent)
                    Button(L("Import CSV…"), action: importCSV).buttonStyle(.quiet)
                    Button(L("Add Quota…"), action: addQuota).buttonStyle(.quiet)
                }
            }
            .padding(.top, 60)
        } else {
            let now = container.now, tools = store.tools
            let summaries = AIUsageMath.summaries(store.records, days: 30, now: now)
            headline(summaries)
            if !store.quotas.isEmpty { quotas(now: now) }
            trend(now: now, tools: tools)
            if summaries.count > 1 { byTool(summaries, tools: tools, now: now) }
            if !store.records.isEmpty { records }
            Text(L("Your own entries, kept apart from the automatic statistics. What is left of a quota is marked “official” only when it follows from the provider's own figures."))
                .font(NX.Font.caption).foregroundStyle(NX.textTertiary).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Summary

    private func headline(_ all: [ToolSummary]) -> some View {
        let sources = all.reduce(into: Set<DataProvenance>()) { $0.formUnion($1.provenances) }.sorted { $0.rawValue < $1.rawValue }
        return Headline(
            label: L("Tokens") + " · " + L("Last 30 days"), value: NXFormat.compact(Double(all.map(\.tokens).reduce(0, +))),
            notes: all.isEmpty
                ? [(L("No usage recorded in the last 30 days."), "")]
                : [(listed(all.map(\.tool)), "")] + sources.map { ($0.title, $0.explanation) }
        ) {
            MetricBlock(label: L("Requests"), value: NXFormat.integer(all.map(\.requests).reduce(0, +))).fixedSize()
            MetricBlock(label: L("Active time"), value: NXFormat.duration(all.map(\.minutes).reduce(0, +) * 60)).fixedSize()
        }
    }

    private func byTool(_ rows: [ToolSummary], tools: [String], now: Date) -> some View {
        VStack(alignment: .leading, spacing: NX.Space.xs) {
            SectionTitle(title: L("By Tool"))
            QuietTable(
                rows,
                columns: [
                    .name(L("Tool"), order: \.tool) { r in swatch(NX.series(tools.firstIndex(of: r.tool) ?? 0)) + Text(r.tool) },
                    .figure(L("Tokens"), order: { Double($0.tokens) }) { Text(NXFormat.compact(Double($0.tokens))) },
                    .figure(L("Requests"), order: { Double($0.requests) }) { Text(NXFormat.integer($0.requests)) },
                    .figure(L("Active time"), width: 96, order: \.minutes) { Text(NXFormat.duration($0.minutes * 60)) },
                    .figure(L("Last activity"), width: 96) { Text(NXFormat.relative($0.lastActivity, now: now)).foregroundStyle(NX.textSecondary) },
                ], sortedBy: L("Tokens"))
        }
    }

    // MARK: Trend

    private func trend(now: Date, tools: [String]) -> some View {
        let unit: Calendar.Component = weekly ? .weekOfYear : .day, count = weekly ? 12 : 30
        let rows = weekly ? AIUsageMath.weekly(store.records, weeks: count, now: now) : AIUsageMath.daily(store.records, days: count, now: now)
        let current = Calendar.current.dateInterval(of: unit, for: now)
        let slots = (0..<count).reversed().compactMap { back in current.flatMap { Calendar.current.date(byAdding: unit, value: -back, to: $0.start) } }
        let highest = Dictionary(grouping: rows, by: \.day).values.map { $0.map(value).reduce(0, +) }.max() ?? 0
        let selected = hovered.flatMap { d in slots.last { $0 <= d } }
        return VStack(alignment: .leading, spacing: NX.Space.m) {
            SectionTitle(title: weekly ? L("Weekly trend") : L("Daily trend")) {
                HStack(spacing: 30) {
                    QuietTabs(title: L("Metric"), selection: $metric, options: ManualUsageMetric.allCases.map { ($0, L($0.rawValue)) })
                    QuietTabs(title: L("Range"), selection: $weekly, options: [(false, L("Daily")), (true, L("Weekly"))])
                }
            }
            if rows.isEmpty {
                Text(L("No data in this period.")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
            } else {
                Chart {
                    ForEach(rows) { u in
                        BarMark(x: .value(L("Date"), u.day, unit: unit), y: .value(L(metric.rawValue), value(u)), width: weekly ? .fixed(30) : .fixed(16))
                            .foregroundStyle(by: .value(L("Tool"), u.tool))
                            .opacity(selected == nil || selected == Calendar.current.dateInterval(of: unit, for: u.day)?.start ? 1 : 0.4)
                            .cornerRadius(3)
                    }
                }
                .chartForegroundStyleScale(domain: tools, range: tools.map { color($0, tools) })
                .chartLegend(.hidden)
                .chartXScale(domain: (slots.first ?? now)...(current?.end ?? now))
                .chartYScale(domain: 0...(highest > 0 ? highest * 1.06 : 1))
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { v in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(NX.hairline)
                        AxisValueLabel { if let d = v.as(Double.self) { Text(NXFormat.compact(d)).font(.system(size: 10)).foregroundStyle(NX.textTertiary) } }
                    }
                }
                .chartXAxis {
                    let step = weekly ? 2 : 5
                    AxisMarks(values: slots.enumerated().filter { (count - 1 - $0.offset) % step == 0 }.map { slotMiddle($0.element, unit) }) { v in
                        AxisValueLabel(anchor: .top) {
                            if let d = v.as(Date.self) {
                                Text(NXFormat.day(Calendar.current.dateInterval(of: unit, for: d)?.start ?? d)).font(.system(size: 10)).foregroundStyle(NX.textTertiary).fixedSize()
                            }
                        }
                    }
                }
                .chartPointer($hovered, mark: selected.map { slotMiddle($0, unit) }, gap: weekly ? 23 : 16) { tip(rows, at: selected ?? now, unit: unit, tools: tools) }
                .frame(height: 200)
            }
        }
    }

    private func color(_ tool: String, _ tools: [String]) -> Color { tools.count > 1 ? NX.series(tools.firstIndex(of: tool) ?? 0) : NX.data }

    private func value(_ u: DailyUsage) -> Double {
        switch metric {
        case .tokens: Double(u.tokens)
        case .requests: Double(u.requests)
        case .minutes: u.minutes
        }
    }

    private func tip(_ rows: [DailyUsage], at start: Date, unit: Calendar.Component, tools: [String]) -> ChartTip {
        let own = rows.filter { Calendar.current.dateInterval(of: unit, for: $0.day)?.start == start }
        let written: (Double) -> String = { metric == .minutes ? NXFormat.duration($0 * 60) : NXFormat.compact($0) }
        return ChartTip(
            title: weekly ? L("Week of %@", NXFormat.day(start)) : NXFormat.longDay(start),
            rows: own.isEmpty ? [(L("No records"), "", nil)] : own.map { ($0.tool, written(value($0)), color($0.tool, tools)) })
    }

    // MARK: Quotas

    private func quotas(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            SectionTitle(title: L("Quotas & resets"), detail: "\(store.quotas.count)")
            ForEach(store.quotas) { q in
                Button { editQuota(q) } label: { QuotaRow(quota: q, now: now) }
                    .buttonStyle(.plain)
                    .hoverHighlight(radius: NX.Radius.small)
                    .padding(.horizontal, -8)
            }
        }
    }

    // MARK: Records

    private var records: some View {
        VStack(alignment: .leading, spacing: NX.Space.xs) {
            SectionTitle(title: L("Records"), detail: "\(store.records.count)") {
                if !selection.isEmpty {
                    Button(L("Delete Selected"), role: .destructive) { store.deleteRecords(selection); selection.removeAll() }.buttonStyle(.quiet(NX.critical))
                }
            }
            // A list, not a table, because a table draws lines between its rows.
            VStack(spacing: 0) {
                RecordCells(
                    date: Text(L("Date")), tool: Text(L("Tool")), requests: Text(L("Requests")), input: Text(L("Input")), output: Text(L("Output")), minutes: Text(L("Minutes")),
                    source: Text(L("Source")), note: Text(L("Note"))
                )
                .font(NX.Font.caption).foregroundStyle(NX.textTertiary).frame(height: 26)
                List(store.records.sorted { $0.date > $1.date }.prefix(500), selection: $selection) { r in
                    RecordCells(
                        date: Text(NXFormat.day(r.date)).foregroundStyle(NX.textSecondary), tool: Text(r.tool), requests: count(r.requests), input: count(r.inputTokens), output: count(r.outputTokens),
                        minutes: Text(r.activeMinutes.map { NXFormat.number($0, digits: 0) } ?? "—"), source: Text(r.provenance.title).foregroundStyle(NX.textSecondary),
                        note: Text(r.note).foregroundStyle(NX.textSecondary)
                    )
                    .font(NX.Font.callout).frame(height: 28)
                    .listRowSeparator(.hidden).listRowInsets(EdgeInsets())
                }
                .listStyle(.plain).scrollContentBackground(.hidden).environment(\.defaultMinListRowHeight, 28)
                .contextMenu(forSelectionType: UUID.self) { ids in
                    Button(L("Edit…")) { if let id = ids.first, let r = store.records.first(where: { $0.id == id }) { editRecord(r) } }
                    Button(L("Delete"), role: .destructive) { store.deleteRecords(ids) }
                } primaryAction: { ids in
                    if let id = ids.first, let r = store.records.first(where: { $0.id == id }) { editRecord(r) }
                }
                .frame(height: min(336, CGFloat(store.records.count) * 28 + 4))
                .padding(.horizontal, -8)
            }
        }
    }

    private func count(_ n: Int?) -> Text { Text(n.map { NXFormat.compact(Double($0)) } ?? "—") }
}

/// One line of the records, or their headings.
private struct RecordCells: View {
    var date, tool, requests, input, output, minutes, source, note: Text

    var body: some View {
        HStack(spacing: NX.Space.m) {
            date.frame(width: 80, alignment: .leading)
            tool.frame(maxWidth: .infinity, alignment: .leading)
            requests.frame(width: 60, alignment: .trailing)
            input.frame(width: 60, alignment: .trailing)
            output.frame(width: 60, alignment: .trailing)
            minutes.frame(width: 52, alignment: .trailing)
            source.frame(width: 96, alignment: .leading).padding(.leading, NX.Space.l)
            note.frame(maxWidth: .infinity, alignment: .leading)
        }
        .monospacedDigit().lineLimit(1)
    }
}

/// A quota the user entered: what it is, how much is used, what is left of it.
struct QuotaRow: View {
    var quota: AIQuota
    var now: Date

    var body: some View {
        let remaining = AIUsageMath.remaining(quota, now: now)
        HStack(spacing: NX.Space.xl) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(quota.tool).font(NX.Font.body)
                    Text(quota.label).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
                }
                Text(schedule).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 5) {
                Text(L("Used %@ of %@ %@", quota.used.map { NXFormat.number($0) } ?? "?", quota.limit.map { NXFormat.number($0) } ?? "?", quota.unit))
                    .font(NX.Font.caption).foregroundStyle(NX.textSecondary)
                switch remaining {
                case .known(_, let f), .userTracked(_, let f):
                    MeterBar(fraction: 1 - f, color: f < 0.15 ? NX.critical : (f < 0.35 ? NX.warning : NX.data))
                case .unknown:
                    MeterBar(fraction: nil)
                }
            }
            .frame(width: 200)
            left(remaining).frame(width: 124, alignment: .trailing)
        }
        .monospacedDigit().lineLimit(1)
        .padding(.horizontal, 8).frame(minHeight: 48)
        .contentShape(Rectangle())
        .help(quota.note.isEmpty ? quota.provenance.explanation : quota.note)
    }

    private var schedule: String {
        quota.reset.title + (AIUsageMath.nextReset(quota.reset, after: now).map { " · " + L("next %@", NXFormat.relative($0, now: now)) } ?? "")
    }

    /// The figure, and on whose word it stands.
    private func left(_ r: QuotaRemaining) -> some View {
        let (value, basis): (String, String) =
            switch r {
            case .known(let rem, _): (L("%@ left", NXFormat.number(rem)), L("official"))
            case .userTracked(let rem, _): (L("%@ left", NXFormat.number(rem)), L("by your entries"))
            case .unknown(let reason): ("—", AIUsageMath.isOutdated(quota, now: now) ? L("Reset since; update the used amount") : reason)
            }
        return VStack(alignment: .trailing, spacing: 1) {
            Text(value).font(NX.Font.body)
            Text(basis).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
        }
    }
}

struct AIRecordEditor: View {
    @State var record: AIUsageRecord
    var isNew: Bool
    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?
    @State private var showHelp = false

    var body: some View {
        VStack(spacing: 0) {
            AIHelpReminder(onOpen: { showHelp = true })
            Form {
                TextField(L("Tool"), text: $record.tool, prompt: Text(L("e.g. Assistant A")))
                DatePicker(L("Date"), selection: $record.date)
                TextField(L("Requests"), value: $record.requests, format: .number)
                TextField(L("Input tokens"), value: $record.inputTokens, format: .number)
                TextField(L("Output tokens"), value: $record.outputTokens, format: .number)
                TextField(L("Active minutes"), value: $record.activeMinutes, format: .number)
                Picker(L("Source"), selection: $record.provenance) {
                    ForEach(DataProvenance.allCases.filter { $0 != .simulated }, id: \.self) { Text($0.title).tag($0) }
                }
                Text(record.provenance.explanation).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
                TextField(L("Note"), text: $record.note)
                Text(L("Leave unknown fields empty; empty means unknown, not zero.")).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
            }
            .formStyle(.grouped)
            if let error { Text(error).foregroundStyle(NX.critical).font(NX.Font.callout).padding(.horizontal, 20) }
            HStack {
                Spacer()
                Button(L("Cancel"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? L("Add Record") : L("Save")) {
                    do { try container.workspace.ai.upsert(record); dismiss() } catch { self.error = (error as? LocalizedError)?.errorDescription }
                }
                .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
            .padding(16)
        }
        .frame(width: 480, height: 640)
        .sheet(isPresented: $showHelp) { AIUsageHelpView() }
    }
}

struct AIQuotaEditor: View {
    @State var quota: AIQuota
    var isNew: Bool
    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss
    @State private var resetKind = 0
    @State private var hour = 0
    @State private var weekday = 2
    @State private var day = 1
    @State private var error: String?
    @State private var showHelp = false

    init(quota: AIQuota, isNew: Bool) {
        _quota = State(initialValue: quota)
        self.isNew = isNew
        switch quota.reset {
        case .none: break
        case .daily(let h, _): _resetKind = State(initialValue: 1); _hour = State(initialValue: h)
        case .weekly(let wd, let h): _resetKind = State(initialValue: 2); _weekday = State(initialValue: wd); _hour = State(initialValue: h)
        case .monthly(let d): _resetKind = State(initialValue: 3); _day = State(initialValue: d)
        case .fixed: break
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section(L("Quota")) {
                    TextField(L("Tool"), text: $quota.tool)
                    TextField(L("Name"), text: $quota.label, prompt: Text(L("e.g. Monthly premium requests")))
                    TextField(L("Unit"), text: $quota.unit)
                    TextField(L("Limit"), value: $quota.limit, format: .number)
                    TextField(L("Used"), value: $quota.used, format: .number)
                    Picker(L("Source of these figures"), selection: $quota.provenance) {
                        ForEach(DataProvenance.allCases.filter { $0 != .simulated }, id: \.self) { Text($0.title).tag($0) }
                    }
                    Text(quota.provenance.explanation).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
                }
                Section(L("Reset schedule")) {
                    Picker(L("Resets"), selection: $resetKind) {
                        Text(L("Never")).tag(0); Text(L("Daily")).tag(1); Text(L("Weekly")).tag(2); Text(L("Monthly")).tag(3)
                    }
                    if resetKind == 1 || resetKind == 2 { Stepper(L("At %@:00", hour), value: $hour, in: 0...23) }
                    if resetKind == 2 {
                        Picker(L("Weekday"), selection: $weekday) {
                            ForEach(1...7, id: \.self) { Text(NXLocalization.shared.calendar.weekdaySymbols[$0 - 1]).tag($0) }
                        }
                    }
                    if resetKind == 3 { Stepper(L("On day %@", day), value: $day, in: 1...28) }
                }
                Section { TextField(L("Note"), text: $quota.note) }
            }
            .formStyle(.grouped)
            if let error { Text(error).foregroundStyle(NX.critical).font(NX.Font.callout).padding(.horizontal, 20) }
            HStack {
                if !isNew { Button(L("Delete"), role: .destructive) { container.workspace.ai.deleteQuota(quota.id); dismiss() } }
                Button(L("Help documentation")) { showHelp = true }.buttonStyle(.link)
                Spacer()
                Button(L("Cancel"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? L("Add Quota") : L("Save")) { save() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
            .padding(16)
        }
        .frame(width: 480, height: 600)
        .sheet(isPresented: $showHelp) { AIUsageHelpView() }
    }

    private func save() {
        var q = quota
        switch resetKind {
        case 1: q.reset = .daily(hour: hour, minute: 0)
        case 2: q.reset = .weekly(weekday: weekday, hour: hour)
        case 3: q.reset = .monthly(day: day)
        default: q.reset = .none
        }
        q.updatedAt = .now
        do { try container.workspace.ai.upsert(q); dismiss() } catch { self.error = (error as? LocalizedError)?.errorDescription }
    }
}
