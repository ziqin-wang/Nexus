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
    @AppStorage("usage.tab") private var tab: UsageTab = .overview
    @AppStorage("usage.range") private var range: UsageRange = .week
    @State private var source: LocalSource?
    @State private var editingRecord: AIUsageRecord?
    @State private var editingQuota: AIQuota?
    @State private var showHelp = false

    private var usage: LocalUsageStore { container.usage }

    var body: some View {
        Page {
            if usage.hasStatistics || usage.scanned != nil {
                UsageStatusBar(store: usage, prices: container.prices, openPrices: { tab = .prices }, openQuality: { tab = .quality })
                    .frame(maxWidth: tab == .prices || tab == .quality ? 860 : .infinity).frame(maxWidth: .infinity)
                    .padding(.bottom, tab == .prices || tab == .quality ? NX.Space.s : 0)
            }
            switch tab {
            case .overview:
                if usage.hasStatistics {
                    MissingPriceNotice(store: usage, prices: container.prices) { tab = .prices }
                    FurtherToolsOffer(store: usage)
                    UsageOverview(store: usage, range: $range, source: $source) { tab = .calls }
                } else {
                    UsageAuthorizationCard(store: usage)
                }
            case .calls:
                if usage.hasStatistics { UsageCalls(store: usage) } else { UsageAuthorizationCard(store: usage) }
            case .prices:
                if usage.hasStatistics { UsagePrices(store: usage, prices: container.prices) } else { UsageAuthorizationCard(store: usage) }
            case .quality:
                UsageQuality(store: usage)
            case .manual:
                ManualUsageView(editingRecord: $editingRecord, editingQuota: $editingQuota, showHelp: $showHelp)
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
                Button { showHelp = true } label: { Label(L("Help documentation"), systemImage: "questionmark.circle") }
                    .help(L("Help documentation"))
                if usage.enabled {
                    Button { usage.refresh() } label: { Label(L("Refresh"), systemImage: "arrow.clockwise") }
                        .help(L("Catch up now")).disabled(usage.busy)
                }
            }
        }
        .sheet(item: $editingRecord) { r in AIRecordEditor(record: r, isNew: !container.workspace.ai.records.contains { $0.id == r.id }) }
        .sheet(item: $editingQuota) { q in AIQuotaEditor(quota: q, isNew: !container.workspace.ai.quotas.contains { $0.id == q.id }) }
        .sheet(isPresented: $showHelp) { AIUsageHelpView() }
        .onChange(of: router.newItemRequest) {
            tab = .manual
            editingRecord = AIUsageRecord(tool: container.workspace.ai.tools.first ?? "", date: .now, provenance: .manualEntry)
        }
        .onChange(of: router.refreshRequest) { usage.refresh() }
    }
}

/// Manual and imported records and quotas. Totals stay separate from the automatic statistics.
struct ManualUsageView: View {
    @Environment(AppContainer.self) private var container
    @Environment(ToastCenter.self) private var toasts
    @Binding var editingRecord: AIUsageRecord?
    @Binding var editingQuota: AIQuota?
    @Binding var showHelp: Bool
    @State private var metric: ManualUsageMetric = .tokens
    @State private var weekly = false
    @State private var selection = Set<UUID>()

    private var store: AIUsageStore { container.workspace.ai }

    private func newRecord() -> AIUsageRecord {
        AIUsageRecord(tool: store.tools.first ?? "", date: .now, provenance: .manualEntry)
    }

    var body: some View {
        let now = container.now
        let tools = store.tools
        VStack(alignment: .leading, spacing: NX.Space.l) {
            HStack {
                Text(L("Manual and imported records · separate totals")).font(NX.Font.sectionTitle)
                Spacer()
                Button(L("Import CSV…")) { importCSV() }
                Button(L("Add Quota…")) { editingQuota = AIQuota(tool: tools.first ?? "", label: "", provenance: .manualEntry) }
                Button(L("Add Record")) { editingRecord = newRecord() }.buttonStyle(.borderedProminent)
            }
            if store.records.isEmpty && store.quotas.isEmpty {
                Card {
                    EmptyStateView(
                        symbol: "square.and.pencil", title: L("No manual records"),
                        message: L("Entries you type in or import from CSV, and quotas you know, appear here. They never add to the automatic statistics or count as official remaining quota."))
                }
            } else {
                Notice(tone: .info, title: L("Where these numbers come from"),
                       message: L("Every figure carries a source label. Remaining quota is marked “official” when it follows from the provider's own figures and “by your entries” when you typed them in or imported them; local statistics never imply how much server-side quota remains."),
                       actionTitle: L("Help documentation"), action: { showHelp = true })
                summaryRow(now: now, tools: tools)
                trendCard(now: now, tools: tools)
                quotasCard(now: now)
                recordsCard
            }
        }
    }

    private func importCSV() {
        guard let url = FilePanels.chooseFile(title: L("Import usage CSV"), allowedExtensions: ["csv", "txt"]),
              let data = try? Data(contentsOf: url), data.count < 10_000_000 else { return }
        let (ok, skipped) = store.importCSV(String(decoding: data, as: UTF8.self))
        toasts.show(L("Imported %@ records, skipped %@", ok, skipped), tone: ok > 0 ? .good : .warning)
    }

    // MARK: Summary

    private func summaryRow(now: Date, tools: [String]) -> some View {
        let summaries = AIUsageMath.summaries(store.records, days: 30, now: now)
        return VStack(alignment: .leading, spacing: NX.Space.s) {
            SectionTitle(title: L("Last 30 days"))
            if summaries.isEmpty {
                Card { Text(L("No usage recorded in the last 30 days.")).font(NX.Font.callout).foregroundStyle(NX.textSecondary) }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: NX.Space.l)], spacing: NX.Space.l) {
                ForEach(summaries) { s in
                    Card {
                        VStack(alignment: .leading, spacing: NX.Space.m) {
                            HStack {
                                IconTile(symbol: "sparkles", color: NX.series(tools.firstIndex(of: s.tool) ?? 0), size: 26)
                                Text(s.tool).font(NX.Font.cardTitle)
                                Spacer()
                                ForEach(Array(s.provenances).sorted { $0.rawValue < $1.rawValue }, id: \.self) { ProvenanceBadge(provenance: $0) }
                            }
                            HStack(spacing: NX.Space.l) {
                                MetricBlock(label: L("Tokens"), value: NXFormat.compact(Double(s.tokens)), font: NX.Font.metricM)
                                MetricBlock(label: L("Requests"), value: NXFormat.integer(s.requests), font: NX.Font.metricM)
                                MetricBlock(label: L("Active time"), value: NXFormat.duration(s.minutes * 60), font: NX.Font.metricM)
                            }
                            Text(L("Last activity %@", NXFormat.relative(s.lastActivity))).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
                        }
                    }
                }
            }
        }
    }

    // MARK: Trend

    private func trendCard(now: Date, tools: [String]) -> some View {
        let rows = weekly ? AIUsageMath.weekly(store.records, weeks: 12, now: now) : AIUsageMath.daily(store.records, days: 30, now: now)
        let value: (DailyUsage) -> Double = { u in
            switch metric {
            case .tokens: Double(u.tokens)
            case .requests: Double(u.requests)
            case .minutes: u.minutes
            }
        }
        return Card {
            VStack(alignment: .leading, spacing: NX.Space.m) {
                CardHeader(weekly ? L("Weekly trend") : L("Daily trend"), symbol: "chart.bar.fill") {
                    Picker("", selection: $metric) { ForEach(ManualUsageMetric.allCases) { Text(L($0.rawValue)).tag($0) } }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                    Picker("", selection: $weekly) { Text(L("Daily")).tag(false); Text(L("Weekly")).tag(true) }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                FlowLayout(spacing: NX.Space.m) {
                    ForEach(Array(tools.enumerated()), id: \.element) { i, t in LegendSwatch(color: NX.series(i), label: t).fixedSize() }
                }
                if rows.isEmpty {
                    Text(L("No data in this period.")).font(NX.Font.callout).foregroundStyle(NX.textSecondary).frame(height: 200)
                } else {
                    Chart(rows) { u in
                        BarMark(x: .value(L("Date"), u.day, unit: weekly ? .weekOfYear : .day), y: .value(L(metric.rawValue), value(u)))
                            .foregroundStyle(by: .value(L("Tool"), u.tool))
                            .cornerRadius(2)
                    }
                    .chartForegroundStyleScale(domain: tools, range: tools.indices.map { NX.series($0) })
                    .chartLegend(.hidden)
                    .chartYAxis {
                        AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { v in
                            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(NX.hairline)
                            AxisValueLabel { if let d = v.as(Double.self) { Text(NXFormat.compact(d)).font(.system(size: 10)) } }
                        }
                    }
                    .chartXAxis {
                        AxisMarks(values: .automatic(desiredCount: 8)) { _ in
                            AxisValueLabel(format: .nxDateTime.month(.abbreviated).day()).font(.system(size: 10))
                        }
                    }
                    .frame(height: 220)
                }
            }
        }
    }

    // MARK: Quotas

    private func quotasCard(now: Date) -> some View {
        Card {
            VStack(alignment: .leading, spacing: NX.Space.m) {
                CardHeader(L("Quotas & resets"), symbol: "gauge.with.dots.needle.67percent") {
                    Button(L("Add Quota…")) { editingQuota = AIQuota(tool: store.tools.first ?? "", label: "", provenance: .manualEntry) }.controlSize(.small)
                }
                if store.quotas.isEmpty {
                    Text(L("No quotas tracked. Add one with the limit and reset schedule you know.")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
                }
                ForEach(store.quotas) { q in
                    QuotaRow(quota: q, now: now)
                        .contentShape(Rectangle())
                        .onTapGesture { editingQuota = q }
                    if q.id != store.quotas.last?.id { Divider() }
                }
            }
        }
    }

    // MARK: Records

    private var recordsCard: some View {
        Card(padding: 0) {
            VStack(alignment: .leading, spacing: 0) {
                CardHeader(L("Records"), symbol: "list.bullet.rectangle", subtitle: L("%@ entries", store.records.count)) {
                    Button(L("Delete Selected"), role: .destructive) { store.deleteRecords(selection); selection.removeAll() }
                        .controlSize(.small).disabled(selection.isEmpty)
                }
                .padding(NX.Space.l)
                Table(store.records.sorted { $0.date > $1.date }.prefix(500).map { $0 }, selection: $selection) {
                    TableColumn(L("Date")) { r in Text(NXFormat.day(r.date)).monospacedDigit() }.width(70)
                    TableColumn(L("Tool"), value: \.tool).width(min: 100, ideal: 140)
                    TableColumn(L("Requests")) { r in Text(r.requests.map { NXFormat.integer($0) } ?? "—").monospacedDigit() }.width(70)
                    TableColumn(L("Input")) { r in Text(r.inputTokens.map { NXFormat.compact(Double($0)) } ?? "—").monospacedDigit() }.width(70)
                    TableColumn(L("Output")) { r in Text(r.outputTokens.map { NXFormat.compact(Double($0)) } ?? "—").monospacedDigit() }.width(70)
                    TableColumn(L("Minutes")) { r in Text(r.activeMinutes.map { NXFormat.number($0, digits: 0) } ?? "—").monospacedDigit() }.width(60)
                    TableColumn(L("Source")) { r in ProvenanceBadge(provenance: r.provenance) }.width(90)
                    TableColumn(L("Note"), value: \.note)
                }
                .contextMenu(forSelectionType: UUID.self) { ids in
                    Button(L("Edit…")) { if let id = ids.first, let r = store.records.first(where: { $0.id == id }) { editingRecord = r } }
                    Button(L("Delete"), role: .destructive) { store.deleteRecords(ids) }
                } primaryAction: { ids in
                    if let id = ids.first, let r = store.records.first(where: { $0.id == id }) { editingRecord = r }
                }
                .frame(height: 320)
            }
        }
    }
}

struct QuotaRow: View {
    var quota: AIQuota
    var now: Date

    var body: some View {
        let remaining = AIUsageMath.remaining(quota, now: now)
        HStack(alignment: .top, spacing: NX.Space.l) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(quota.tool).font(NX.Font.bodyMedium)
                    ProvenanceBadge(provenance: quota.provenance)
                }
                Text(quota.label).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
                HStack(spacing: 4) {
                    Image(systemName: "arrow.counterclockwise").font(.system(size: 9))
                    Text(quota.reset.title)
                    if let next = AIUsageMath.nextReset(quota.reset, after: now) { Text("· " + L("next %@", NXFormat.relative(next, now: now))) }
                }
                .font(NX.Font.caption).foregroundStyle(NX.textTertiary)
            }
            .frame(width: 280, alignment: .leading)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(L("Used %@ of %@ %@", quota.used.map { NXFormat.number($0) } ?? "?", quota.limit.map { NXFormat.number($0) } ?? "?", quota.unit))
                        .font(NX.Font.callout).monospacedDigit()
                    Spacer()
                    remainingLabel(remaining)
                }
                switch remaining {
                case .known(_, let f), .userTracked(_, let f):
                    MeterBar(fraction: 1 - f, color: f < 0.15 ? NX.critical : (f < 0.35 ? NX.warning : NX.accent), height: 6)
                case .unknown:
                    MeterBar(fraction: nil, height: 6)
                }
                if !quota.note.isEmpty { Text(quota.note).font(NX.Font.caption).foregroundStyle(NX.textTertiary) }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func remainingLabel(_ r: QuotaRemaining) -> some View {
        switch r {
        case .known(let rem, _):
            Text(L("%@ remaining (official)", NXFormat.number(rem))).font(NX.Font.captionMedium)
        case .userTracked(let rem, _):
            Text(L("%@ remaining (by your entries)", NXFormat.number(rem))).font(NX.Font.captionMedium).foregroundStyle(NX.textSecondary)
        case .unknown(let reason):
            Label(AIUsageMath.isOutdated(quota, now: now) ? L("Reset since; update the used amount") : L("Remaining unknown"), systemImage: "questionmark.circle").font(NX.Font.caption).foregroundStyle(NX.textTertiary).help(reason)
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
