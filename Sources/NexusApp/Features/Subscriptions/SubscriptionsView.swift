import SwiftUI
import NexusCore

/// What the subscription page shows; kept while moving between modules.
@MainActor
@Observable
final class SubscriptionPageState {
    enum Tab: String, CaseIterable, Identifiable {
        case list, calendar, analysis
        var id: String { rawValue }
        var title: String {
            switch self {
            case .list: L("Overview")
            case .calendar: L("Calendar")
            case .analysis: L("Analysis")
            }
        }
    }

    var view: Tab = .list
    var selection: UUID?
    var adding = false
    var editingRates = false
}

struct SubscriptionsView: View {
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router
    @Environment(ToastCenter.self) private var toasts

    private var store: SubscriptionStore { container.workspace.subscriptions }

    var body: some View {
        @Bindable var state = router.subscriptions
        InspectorLayout(isPresented: store.subscription(state.selection) != nil, back: { state.selection = nil }) {
            Group {
                switch state.view {
                case _ where store.subscriptions.isEmpty: SubscriptionsEmpty()
                case .list: SubscriptionOverview()
                case .calendar: SubscriptionCalendar()
                case .analysis: SubscriptionAnalysis()
                }
            }
            .unreadableNotice(store.unreadableCopy)
        } detail: {
            if let s = store.subscription(state.selection) { SubscriptionInspector(subscription: s).id(s.id) }
        }
        .navigationTitle(L("Subscriptions"))
        .toolbar {
            ModeToolbarBadge()
            ToolbarItem(placement: .principal) {
                Picker(L("View"), selection: $state.view) { ForEach(SubscriptionPageState.Tab.allCases) { Text($0.title).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden()
                    .disabled(store.subscriptions.isEmpty)
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button(L("Exchange Rates…")) { state.editingRates = true }
                    Divider()
                    Button(L("Export to Calendar (.ics)…")) { export("nexus-subscriptions.ics", SubscriptionExport.calendar(store.subscriptions, now: .now)) }
                    Button(L("Export as Table (.csv)…")) { export("nexus-subscriptions.csv", SubscriptionExport.csv(store.subscriptions, now: .now)) }
                } label: { Label(L("More"), systemImage: "ellipsis") }
                    .menuIndicator(.hidden)
                    .disabled(store.subscriptions.isEmpty)
            }
            ToolbarItem(placement: .primaryAction) {
                Button { state.adding = true } label: { Label(L("Add subscription"), systemImage: "plus") }.help(L("Add subscription (⌘N)"))
            }
        }
        .sheet(isPresented: $state.adding) { AddSubscriptionSheet() }
        .sheet(isPresented: $state.editingRates) { ExchangeRatesEditor() }
        .onChange(of: router.newItemRequest) { state.adding = true }
    }

    private func export(_ name: String, _ text: String) {
        if FilePanels.save(data: Data(text.utf8), suggestedName: name) { toasts.show(L("Exported")) }
    }
}

private struct SubscriptionsEmpty: View {
    @Environment(Router.self) private var router

    var body: some View {
        EmptyStateView(symbol: "creditcard", title: L("Know what you pay for"),
                       message: L("Add one the way you would say it, such as “ChatGPT Plus 20 USD on the 26th”, or paste a whole list. Everything stays on this Mac.")) {
            Button(L("Add subscription")) { router.subscriptions.adding = true }.buttonStyle(.borderedProminent)
        }
        .frame(maxHeight: .infinity)
        .background(NX.canvas)
    }
}

// MARK: - Overview

struct SubscriptionOverview: View {
    enum Sort: String, CaseIterable, Identifiable {
        case date, cost, name, category
        var id: String { rawValue }
        var title: String {
            switch self {
            case .date: L("Next charge")
            case .cost: L("Cost")
            case .name: L("Name")
            case .category: L("Category")
            }
        }
    }

    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router
    @AppStorage("subscriptions.sort") private var sort = Sort.date
    @AppStorage("subscriptions.showPast") private var showPast = false
    @State private var search = ""

    private var store: SubscriptionStore { container.workspace.subscriptions }

    var body: some View {
        let now = container.now, summary = store.summary(rates: container.settings.exchangeRates)
        let found = store.subscriptions.filter { s in
            search.isEmpty || [s.name, s.plan, L(s.category), s.paymentNote, s.account ?? "", s.notes].contains { $0.localizedCaseInsensitiveContains(search) }
        }
        let current = found.filter { $0.status(now: now).isCurrent }
        let resting = found.filter { [.paused, .cancelled].contains($0.status(now: now)) }
        let ended = found.filter { $0.status(now: now) == .ended }
        Page(maxWidth: 980, spacing: 28) {
            if search.isEmpty {
                SpendingHeader(summary: summary)
                ChargeStrip(days: 30, now: now) { router.subscriptions.selection = $0 }
                InsightList()
            }
            if found.isEmpty {
                EmptyStateView(symbol: "magnifyingglass", title: L("No matches"), message: L("Try another search term."))
            }
            if !current.isEmpty { section(current, now: now) }
            if !resting.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    SectionTitle(title: L("Paused or Cancelled"), detail: "\(resting.count)")
                    ForEach(resting.sorted { $0.name < $1.name }) { SubscriptionRow(subscription: $0, now: now) }
                }
            }
            if !ended.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    SectionTitle(title: L("Ended"), detail: "\(ended.count)") {
                        Button(showPast ? L("Hide") : L("Show")) { withAnimation(.smooth(duration: 0.2)) { showPast.toggle() } }.buttonStyle(.quiet)
                    }
                    if showPast || !search.isEmpty { ForEach(ended.sorted { ($0.endDate ?? .distantPast) > ($1.endDate ?? .distantPast) }) { SubscriptionRow(subscription: $0, now: now) } }
                }
            }
        }
        .searchable(text: $search, placement: .toolbar, prompt: L("Name, category, account…"))
    }

    @ViewBuilder private func section(_ list: [Subscription], now: Date) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            SectionTitle(title: L("In Use"), detail: "\(list.count)") {
                Menu {
                    Picker(L("Sort"), selection: $sort) { ForEach(Sort.allCases) { Text($0.title).tag($0) } }.pickerStyle(.inline).labelsHidden()
                } label: { Text(sort.title).font(NX.Font.callout) }
                    .menuStyle(.borderlessButton).tint(NX.textSecondary).fixedSize().help(L("Sort"))
            }
            if sort == .category {
                let groups = Dictionary(grouping: list, by: \.category).sorted { total($0.value) > total($1.value) }
                ForEach(groups, id: \.key) { name, items in
                    Text(L(name)).font(NX.Font.captionMedium).foregroundStyle(NX.textSecondary).padding(.top, NX.Space.m).padding(.bottom, 2)
                    ForEach(items.sorted { cost($0) > cost($1) }) { SubscriptionRow(subscription: $0, now: now) }
                }
            } else {
                ForEach(sorted(list, now: now)) { SubscriptionRow(subscription: $0, now: now) }
            }
        }
    }

    private func sorted(_ list: [Subscription], now: Date) -> [Subscription] {
        switch sort {
        case .cost: return list.sorted { cost($0) > cost($1) }
        case .name, .category: return list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .date:
            let dates = Dictionary(uniqueKeysWithValues: list.map { ($0.id, SubscriptionMath.nextRenewal($0, now: now)) })
            return list.sorted { (dates[$0.id]!, $0.name) < (dates[$1.id]!, $1.name) }
        }
    }

    /// Comparable across currencies as far as rates are known.
    private func cost(_ s: Subscription) -> Double {
        let monthly = SubscriptionMath.monthlyCost(s)
        return (container.settings.exchangeRates.rate(for: s.currency).map { monthly * $0 } ?? monthly).doubleValue
    }

    private func total(_ list: [Subscription]) -> Double { list.map(cost).reduce(0, +) }
}

/// The answer to "what does all this cost me?" in one line of figures.
private struct SpendingHeader: View {
    var summary: SubscriptionSummary
    @Environment(Router.self) private var router

    var body: some View {
        VStack(alignment: .leading, spacing: NX.Space.m) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .lastTextBaseline, spacing: 40) { hero; Spacer(minLength: 0); figures }
                VStack(alignment: .leading, spacing: NX.Space.l) { hero; HStack(alignment: .lastTextBaseline, spacing: 32) { figures } }
            }
            if !summary.missingRates.isEmpty {
                Notice(tone: .info, title: L("Not included: amounts in %@", summary.missingRates.joined(separator: ", ")),
                       message: L("Enter an exchange rate to add them up. NEXUS never looks rates up online."), actionTitle: L("Set Rates")) { router.subscriptions.editingRates = true }
            }
        }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(L("Per month")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
            Text(NXFormat.currency(summary.monthly, code: summary.currency)).font(NX.Font.hero).contentTransition(.numericText()).lineLimit(1).fixedSize()
            Text(L("%@ a year · %@", NXFormat.currency(summary.yearly, code: summary.currency), counts))
                .font(NX.Font.callout).foregroundStyle(NX.textSecondary).lineLimit(1).fixedSize()
        }
        .accessibilityElement(children: .combine)
    }

    /// What the figure is made of; trials and lapsed plans are listed below but cost nothing now.
    private var counts: String {
        ([LP("%@ subscription", "%@ subscriptions", summary.activeCount)]
            + (summary.trialCount > 0 ? [LP("%@ trial", "%@ trials", summary.trialCount)] : [])
            + (summary.overdueCount > 0 ? [L("%@ overdue", summary.overdueCount)] : [])).joined(separator: " · ")
    }

    @ViewBuilder private var figures: some View {
        MetricBlock(label: L("Still due this month"), value: NXFormat.currency(summary.remainingThisMonth, code: summary.currency)).fixedSize()
            .help(L("Charges not made yet, up to the end of the month"))
        MetricBlock(label: L("Next 12 months"), value: NXFormat.currency(summary.nextYear, code: summary.currency)).fixedSize()
            .help(L("The real charges to come, not an average"))
        if summary.afterTrials > 0 {
            MetricBlock(label: L("After trials"), value: "+" + NXFormat.currency(summary.afterTrials, code: summary.currency), unit: L("/mo")).fixedSize()
        }
    }
}

/// The charges to come, each on its day.
struct ChargeStrip: View {
    var days: Int
    var now: Date
    /// Stands on a panel of its own, as the one that heads a page.
    var ground = true
    var select: (UUID) -> Void
    @Environment(AppContainer.self) private var container

    var body: some View {
        let c = Calendar.current, today = c.startOfDay(for: now)
        let end = c.date(byAdding: .day, value: days, to: today) ?? now
        let charges = SubscriptionMath.charges(container.workspace.subscriptions.subscriptions, from: today, to: end, now: now).filter { !$0.isPaid }
        let byDay = Dictionary(grouping: charges) { c.startOfDay(for: $0.date) }
        if !charges.isEmpty {
            DayStrip(days: days, now: now, column: 31, markHeight: 26) { day in
                let due = byDay[c.startOfDay(for: day)] ?? []
                if let first = due.first {
                    Button { select(first.subscription.id) } label: {
                        Monogram(name: first.subscription.name, color: first.subscription.color, size: 24)
                            .overlay(alignment: .topTrailing) {
                                if due.count > 1 {
                                    Text("\(due.count)").font(.system(size: 9, weight: .semibold)).foregroundStyle(NX.onAccent)
                                        .frame(minWidth: 13, minHeight: 13).background(NX.accent, in: Circle()).offset(x: 5, y: -5)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .help(due.map { "\($0.subscription.name) · \($0.isExpiry ? L("expires") : NXFormat.currency($0.amount, code: $0.currency))" }.joined(separator: "\n"))
                    .accessibilityLabel(due.map(\.subscription.name).joined(separator: ", "))
                }
            }
            .padding(.horizontal, ground ? NX.Space.s : 0).padding(.top, ground ? NX.Space.m : 5).padding(.bottom, ground ? NX.Space.s : 0)
            .background(ground ? NX.surface : .clear, in: RoundedRectangle(cornerRadius: NX.Radius.card, style: .continuous))
        }
    }
}

/// Decisions waiting to be made. Absent when there are none.
private struct InsightList: View {
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router
    @Environment(ToastCenter.self) private var toasts
    @State private var all = false

    var body: some View {
        let store = container.workspace.subscriptions
        let insights = store.insights()
        if !insights.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                SectionTitle(title: L("Worth a Look"), detail: "\(insights.count)")
                ForEach(all ? insights : Array(insights.prefix(4))) { item in
                    HStack(spacing: 10) {
                        Image(systemName: item.symbol).font(.system(size: 12)).foregroundStyle(item.color).frame(width: 28)
                        Button { router.subscriptions.selection = item.subscription.id } label: {
                            (Text(item.subscription.name).fontWeight(.medium) + Text("  " + item.sentence).foregroundStyle(NX.textSecondary))
                                .font(NX.Font.body).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        action(item, store)
                    }
                    .frame(minHeight: 34)
                    .padding(.horizontal, 8)
                    .hoverHighlight(radius: NX.Radius.small)
                    .padding(.horizontal, -8)
                }
                if insights.count > 4 { Button(all ? L("Show Less") : L("Show All")) { all.toggle() }.buttonStyle(.quiet) }
            }
        }
    }

    @ViewBuilder private func action(_ item: SubscriptionInsight, _ store: SubscriptionStore) -> some View {
        switch item.kind {
        case .overdue, .expiring:
            Button(L("Renewed")) {
                if let before = store.renew(item.subscription.id) { toasts.show(L("%@ renewed", before.name)) { store.restore(before) } }
            }
            .buttonStyle(.quiet(NX.accent))
        case .trialEnding, .bigRenewal:
            if let url = item.subscription.url.flatMap(URL.init(string:)) { Button(L("Manage")) { NSWorkspace.shared.open(url) }.buttonStyle(.quiet(NX.accent)).help(url.absoluteString) }
        default: EmptyView()
        }
    }
}

extension SubscriptionInsight {
    var symbol: String {
        switch kind {
        case .overdue: "exclamationmark.circle"
        case .trialEnding: "hourglass"
        case .expiring, .accessEnding: "calendar.badge.clock"
        case .bigRenewal: "calendar"
        case .priceIncrease: "arrow.up.right"
        }
    }

    var color: Color {
        switch kind {
        case .overdue: NX.critical
        case .trialEnding(let days): days <= 3 ? NX.critical : NX.warning
        case .expiring(let days): days <= 7 ? NX.warning : NX.textSecondary
        default: NX.textSecondary
        }
    }

    var sentence: String {
        let s = subscription, price = NXFormat.currency(s.myPrice, code: s.currency)
        func when(_ d: Int) -> String { NXFormat.due(Calendar.current.date(byAdding: .day, value: d, to: .now) ?? .now) }
        switch kind {
        case .overdue(let days): return LP("expired %@ day ago", "expired %@ days ago", days)
        case .trialEnding(let days): return L("trial ends %@, then %@ %@", when(days), price, s.cycle.title)
        case .expiring(let days): return L("expires %@ and has to be renewed by hand", when(days))
        case .bigRenewal(let days): return L("charges %@ %@", price, when(days))
        case .accessEnding(let days): return L("cancelled, usable until %@", when(days))
        case .priceIncrease(let from, let to, let date):
            return L(date > .now ? "goes from %@ to %@ on %@" : "went from %@ to %@ on %@", NXFormat.currency(from, code: s.currency), NXFormat.currency(to, code: s.currency), NXFormat.day(date))
        }
    }
}

extension Subscription {
    var color: Color { NX.tint(tint) }
}

extension SubscriptionStatus {
    var tone: Tone {
        switch self {
        case .trial: .info
        case .active: .good
        case .overdue: .critical
        case .paused: .paused
        case .cancelled, .ended: .neutral
        }
    }

    var symbol: String {
        switch self {
        case .trial: "hourglass"
        case .active: "checkmark.circle"
        case .overdue: "exclamationmark.circle"
        case .paused: "pause.circle"
        case .cancelled: "xmark.circle"
        case .ended: "circle.dotted"
        }
    }
}

struct SubscriptionRow: View {
    var subscription: Subscription
    var now: Date
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router

    var body: some View {
        let s = subscription, status = s.status(now: now), quiet = !status.isCurrent
        Button { router.subscriptions.selection = router.subscriptions.selection == s.id ? nil : s.id } label: {
            HStack(spacing: 12) {
                Monogram(name: s.name, color: quiet ? NX.textSecondary : s.color)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(s.name).font(NX.Font.body).lineLimit(1)
                        if !s.plan.isEmpty { Text(s.plan).font(NX.Font.callout).foregroundStyle(NX.textSecondary).lineLimit(1) }
                    }
                    Text(L(s.category)).font(NX.Font.caption).foregroundStyle(NX.textTertiary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(when(status)).font(NX.Font.callout).foregroundStyle(color(status))
                    Text(kind(status)).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
                }
                .lineLimit(1)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(NXFormat.currency(s.myPrice, code: s.currency)).font(NX.Font.body).monospacedDigit()
                    Text(s.share == nil ? s.cycle.title : L("%@ · my share", s.cycle.title)).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
                }
                .lineLimit(1)
                .frame(width: 124, alignment: .trailing)
            }
            .opacity(quiet ? 0.75 : 1)
            .padding(.horizontal, 8)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverHighlight(radius: NX.Radius.small, selected: router.subscriptions.selection == s.id)
        .padding(.horizontal, -8)
        .contextMenu { SubscriptionActions(subscription: s) }
        .accessibilityLabel("\(s.name), \(status.title), \(kind(status)) \(when(status)), \(NXFormat.currency(s.myPrice, code: s.currency)) \(s.cycle.title)")
    }

    private func when(_ status: SubscriptionStatus) -> String {
        switch status {
        case .active, .trial, .overdue: NXFormat.due(SubscriptionMath.nextRenewal(subscription, now: now), now: now)
        case .paused: subscription.pausedAt.map(NXFormat.day) ?? "—"
        case .cancelled, .ended: subscription.endDate.map(NXFormat.day) ?? "—"
        }
    }

    private func kind(_ status: SubscriptionStatus) -> String {
        switch status {
        case .active: subscription.autoRenew ? L("Next charge") : L("Expires")
        case .trial: L("Trial ends")
        case .overdue: L("Overdue")
        case .paused: L("Paused")
        case .cancelled: L("Usable until")
        case .ended: L("Ended")
        }
    }

    private func color(_ status: SubscriptionStatus) -> Color {
        if status == .overdue { return NX.critical }
        guard status == .active || status == .trial else { return NX.textSecondary }
        let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: now), to: SubscriptionMath.nextRenewal(subscription, now: now)).day ?? 99
        return days <= 3 ? NX.accent : NX.textPrimary
    }
}

/// Lifecycle steps shared by the row menu and the inspector. Each one can be undone.
struct SubscriptionActions: View {
    var subscription: Subscription
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router
    @Environment(ToastCenter.self) private var toasts

    var body: some View {
        let store = container.workspace.subscriptions, s = subscription, status = s.status(now: .now)
        if let url = s.url.flatMap(URL.init(string:)) { Button(L("Open Management Page")) { NSWorkspace.shared.open(url) } }
        if !s.autoRenew, status.isCurrent { Button(L("Renewed")) { act(L("%@ renewed", s.name)) { store.renew(s.id) } } }
        if status.isCurrent {
            Button(L("Pause")) { act(L("%@ paused", s.name)) { store.pause(s.id) } }
            Button(L("I Cancelled It")) { act(L("%@ marked as cancelled", s.name)) { store.cancel(s.id) } }
        } else {
            Button(L("Resume")) { act(L("%@ is running again", s.name)) { store.resume(s.id) } }
        }
        Divider()
        Button(L("Delete"), role: .destructive) {
            guard let removed = store.delete(s.id) else { return }
            if router.subscriptions.selection == s.id { router.subscriptions.selection = nil }
            toasts.show(L("Deleted “%@”", removed.name)) { store.restore(removed) }
        }
    }

    private func act(_ message: String, _ change: () -> Subscription?) {
        let store = container.workspace.subscriptions
        if let before = change() { toasts.show(message) { store.restore(before) } }
    }
}

// MARK: - Exchange rates

struct ExchangeRatesEditor: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss
    @State private var base = "CNY"
    @State private var rows: [(code: String, rate: String)] = []
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: NX.Space.l) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("Exchange Rates")).font(NX.Font.sectionTitle)
                Text(L("Used only to add up different currencies. You enter them; NEXUS never looks them up online.")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Grid(alignment: .leading, horizontalSpacing: NX.Space.m, verticalSpacing: NX.Space.s) {
                GridRow {
                    Text(L("Add up in")).foregroundStyle(NX.textSecondary)
                    CurrencyMenu(code: Binding(get: { base }, set: { rebase(to: $0) }))
                }
                ForEach(rows.indices.filter { rows[$0].code != base }, id: \.self) { i in
                    GridRow {
                        Text("1 \(rows[i].code) =").foregroundStyle(NX.textSecondary).monospacedDigit()
                        HStack {
                            TextField("0.00", text: Binding(get: { rows[i].rate }, set: { rows[i].rate = $0 })).textFieldStyle(.roundedBorder).frame(width: 110)
                            Text(base).foregroundStyle(NX.textSecondary)
                        }
                    }
                }
            }
            .font(NX.Font.body)
            if let updated = container.settings.exchangeRates.updatedAt { Text(L("Last changed %@", NXFormat.relative(updated))).font(NX.Font.caption).foregroundStyle(NX.textTertiary) }
            if let error { Text(error).foregroundStyle(NX.critical).font(NX.Font.callout) }
            HStack {
                Spacer()
                Button(L("Cancel"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Save")) { save() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 380)
        .panelSurface()
        .onAppear {
            let r = container.settings.exchangeRates
            base = r.baseCurrency
            let used = Set(container.workspace.subscriptions.subscriptions.map(\.currency)).union([r.baseCurrency]).union(r.rates.keys)
            rows = used.sorted().map { ($0, r.rates[$0].map { "\($0)" } ?? "") }
        }
    }

    private func parse(_ text: String) -> Decimal? {
        Decimal(string: text.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces), locale: Locale(identifier: "en_US_POSIX")).flatMap { $0 > 0 && $0 < 1_000_000 ? $0 : nil }
    }

    /// What was typed is restated in the new currency, so the numbers keep meaning the same thing.
    private func rebase(to code: String) {
        var typed: [String: Decimal] = [:]
        for row in rows where row.code != base { typed[row.code] = parse(row.rate) }
        let moved = ExchangeRates(baseCurrency: base, rates: typed).rebased(to: code)
        let codes = Set(rows.map(\.code)).union([base, code])
        base = code
        rows = codes.sorted().map { ($0, moved.rates[$0].map { "\($0)" } ?? "") }
    }

    private func save() {
        do {
            var rates: [String: Decimal] = [:]
            for row in rows where row.code != base && !row.rate.trimmingCharacters(in: .whitespaces).isEmpty {
                guard let d = parse(row.rate) else { throw ValidationError.outOfRange(row.code) }
                rates[row.code] = d
            }
            container.settingsStore.update { $0.exchangeRates = ExchangeRates(baseCurrency: base, rates: rates, updatedAt: .now) }
            dismiss()
        } catch { self.error = (error as? LocalizedError)?.errorDescription }
    }
}

/// The usual currencies by name.
struct CurrencyMenu: View {
    @Binding var code: String

    var body: some View {
        Picker(L("Currency"), selection: $code) {
            ForEach(MoneyInput.codes + (MoneyInput.codes.contains(code) ? [] : [code]), id: \.self) { c in
                Text("\(c)  \(NXLocalization.shared.locale.localizedString(forCurrencyCode: c) ?? "")").tag(c)
            }
        }
        .labelsHidden()
        .fixedSize()
    }
}
