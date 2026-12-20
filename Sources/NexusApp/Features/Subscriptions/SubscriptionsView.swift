import SwiftUI
import Charts
import NexusCore

struct SubscriptionsView: View {
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router
    @State private var editing: Subscription?
    @State private var month = Date()
    @State private var query = ""
    @State private var order = 0
    @State private var chartCurrency = ""
    @State private var selection: UUID?
    @State private var showRates = false

    private var store: SubscriptionStore { container.workspace.subscriptions }

    var body: some View {
        let now = Date()
        let totals = store.totals()
        let currencies = totals.map(\.currency)
        let currency = currencies.contains(chartCurrency) ? chartCurrency : (currencies.first ?? "USD")
        Page {
            if store.subscriptions.contains(where:{ $0.price.rounded(scale:2) != $0.price }) {
                Label(L("Check legacy prices with more than two decimals before editing."), systemImage:"exclamationmark.triangle").foregroundStyle(.orange)
            }
            if store.subscriptions.isEmpty {
                EmptyStateView(symbol: "creditcard", title: L("No subscriptions"),
                               message: L("Track plans, prices and renewal dates. No account sign-in is needed; everything stays on this Mac.")) {
                    Button(L("Add Subscription…")) { editing = newSub() }.buttonStyle(.borderedProminent)
                }
            } else {
                totalsRow(totals)
                HStack(alignment: .top, spacing: NX.Space.l) {
                    upcomingCard(now: now)
                    calendarCard
                }
                HStack(alignment: .top, spacing: NX.Space.l) {
                    trendCard(currency: currency, currencies: currencies, now: now)
                    categoryCard(currency: currency, now: now)
                        .frame(width: 340)
                }
                tableCard(now: now)
            }
        }
        .searchable(text:$query,placement:.toolbar,prompt:L("Find a service or currency"))
        .navigationTitle(L("Subscriptions"))
        .navigationSubtitle(LP("%@ active subscription", "%@ active subscriptions", store.subscriptions.filter { SubscriptionMath.isLive($0, now: now) }.count))
        .toolbar {

            ToolbarItemGroup(placement: .primaryAction) {
                Button { showRates = true } label: { Label(L("Exchange Rates"), systemImage: "arrow.left.arrow.right") }
                    .help(L("Rates you enter manually for converted totals"))
                Button { editing = newSub() } label: { Label(L("Add Subscription"), systemImage: "plus") }.help(L("Add subscription (⌘N)"))
            }
        }
        .sheet(item: $editing) { s in SubscriptionEditor(subscription: s, isNew: !store.subscriptions.contains { $0.id == s.id }) }
        .sheet(isPresented: $showRates) { ExchangeRatesEditor() }
        .onChange(of: router.newItemRequest) { editing = newSub() }
    }

    private func newSub() -> Subscription {
        let cal = Calendar.current
        let start = cal.startOfDay(for: .now)
        return Subscription(name: "", price: 0, currency: container.settings.exchangeRates.baseCurrency, startDate: start,
                            nextRenewal: cal.date(byAdding: .month, value: 1, to: start) ?? start)
    }

    // MARK: Totals

    private func totalsRow(_ totals: [CurrencyTotals]) -> some View {
        let rates = container.settings.exchangeRates
        let converted = SubscriptionMath.converted(totals, rates: rates)
        let charges = SubscriptionMath.monthlySpend(store.subscriptions, months: 1, now: .now)
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 235), alignment: .topLeading)], spacing: NX.Space.l) {
            ForEach(totals) { t in
                Card {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L("%@ · %@ subscriptions", t.currency, t.count)).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
                        Text(NXFormat.currency(t.monthly, code: t.currency)).font(NX.Font.metricL)
                        Text(L("Monthly plan · ") + NXFormat.currency(charges.first { $0.currency == t.currency }?.amount ?? 0, code: t.currency)).font(NX.Font.callout)
                        Text(L("per month · %@ per year", NXFormat.currency(t.yearly, code: t.currency))).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
                    }
                }
            }
            if totals.count > 1 && converted.missingRates.isEmpty {
                Card(fill: NX.accentSoft) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 4) {
                            Text(L("Converted to %@", converted.currency)).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
                            ProvenanceBadge(provenance: .estimated)
                        }
                        Text(NXFormat.currency(converted.monthly, code: converted.currency)).font(NX.Font.metricL)
                        if converted.missingRates.isEmpty {
                            Text(L("per month, using your rates%@", rates.updatedAt.map { " · " + NXFormat.day($0) } ?? "")).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
                        } else {
                            Button(L("Excludes %@ — add rates", converted.missingRates.joined(separator: ", "))) { showRates = true }
                                .buttonStyle(.link).font(NX.Font.caption)
                        }
                    }
                }
            }
        }
    }

    // MARK: Upcoming

    private func upcomingCard(now: Date) -> some View {
        let upcoming = store.upcoming(days: 45)
        return Card {
            VStack(alignment: .leading, spacing: NX.Space.s) {
                CardHeader(L("Upcoming renewals"), symbol: "calendar.badge.clock", subtitle: L("Next 45 days"))
                if upcoming.isEmpty { Text(L("Nothing due.")).font(NX.Font.callout).foregroundStyle(NX.textSecondary) }
                ForEach(upcoming) { u in
                    HStack(spacing: 10) {
                        IconTile(symbol: u.subscription.symbol, color: NX.tint(u.subscription.tint), size: 28)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(u.subscription.name).font(NX.Font.bodyMedium)
                            Text("\(NXFormat.day(u.date)) · \(u.subscription.autoRenew ? L("auto-renews") : L("expires"))")
                                .font(NX.Font.caption).foregroundStyle(NX.textTertiary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(NXFormat.currency(u.subscription.price, code: u.subscription.currency)).font(NX.Font.bodyMedium).monospacedDigit()
                            Text(u.daysAway == 0 ? L("today") : (u.daysAway == 1 ? L("tomorrow") : L("in %@ days", u.daysAway)))
                                .font(NX.Font.caption).foregroundStyle(u.daysAway <= 3 ? NX.warning : NX.textTertiary)
                        }
                    }
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                    .onTapGesture { editing = u.subscription }
                }
            }
        }
    }

    // MARK: Calendar

    private var calendarCard: some View {
        var cal = NXLocalization.shared.calendar
        cal.firstWeekday = Calendar.current.firstWeekday
        let startOfMonth = cal.date(from: cal.dateComponents([.year, .month], from: month)) ?? month
        let days = cal.range(of: .day, in: .month, for: startOfMonth)?.count ?? 30
        let leading = (cal.component(.weekday, from: startOfMonth) - cal.firstWeekday + 7) % 7
        let renewals = SubscriptionMath.renewals(inMonthOf: startOfMonth, subs: store.subscriptions, calendar: cal)
        let symbols = cal.veryShortStandaloneWeekdaySymbols
        let ordered = Array(symbols[(cal.firstWeekday - 1)...] + symbols[..<(cal.firstWeekday - 1)])
        let today = cal.startOfDay(for: .now)
        return Card {
            VStack(alignment: .leading, spacing: NX.Space.s) {
                CardHeader(L("Renewal calendar"), symbol: "calendar") {
                    HStack(spacing: 4) {
                        Button { month = cal.date(byAdding: .month, value: -1, to: month) ?? month } label: { Image(systemName: "chevron.left") }
                        Text(NXFormat.monthYear(startOfMonth)).font(NX.Font.callout).frame(minWidth: 110)
                        Button { month = cal.date(byAdding: .month, value: 1, to: month) ?? month } label: { Image(systemName: "chevron.right") }
                    }
                    .buttonStyle(.borderless)
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 4) {
                    ForEach(Array(ordered.enumerated()), id: \.offset) { _, s in
                        Text(s).font(NX.Font.micro).foregroundStyle(NX.textTertiary).frame(maxWidth: .infinity)
                    }
                    ForEach(0..<leading, id: \.self) { _ in Color.clear.frame(height: 40) }
                    ForEach(1...days, id: \.self) { d in
                        let date = cal.date(byAdding: .day, value: d - 1, to: startOfMonth) ?? startOfMonth
                        let subs = renewals[cal.startOfDay(for: date)] ?? []
                        VStack(spacing: 2) {
                            Text("\(d)").font(.system(size: 11, weight: date == today ? .bold : .regular)).monospacedDigit()
                                .foregroundStyle(date == today ? NX.accent : NX.textPrimary)
                            HStack(spacing: 2) {
                                ForEach(subs.prefix(3), id: \.id) { s in Circle().fill(NX.tint(s.tint)).frame(width: 5, height: 5) }
                            }
                            .frame(height: 6)
                        }
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(subs.isEmpty ? Color.clear : NX.track, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(date == today ? NX.accent.opacity(0.6) : .clear))
                        .help(subs.map { "\($0.name) · \(NXFormat.currency($0.price, code: $0.currency))" }.joined(separator: "\n"))
                    }
                }
            }
        }
    }

    // MARK: Trend & categories

    private func trendCard(currency: String, currencies: [String], now: Date) -> some View {
        let spend = SubscriptionMath.monthlySpend(store.subscriptions, months: 12, now: now).filter { $0.currency == currency || $0.currency == "—" }
        return Card {
            VStack(alignment: .leading, spacing: NX.Space.m) {
                CardHeader(L("Spending trend"), symbol: "chart.bar.fill", subtitle: L("Charges per month · one currency at a time")) {
                    if currencies.count > 1 {
                        Picker("", selection: Binding(get: { currency }, set: { chartCurrency = $0 })) { ForEach(currencies, id: \.self) { Text($0).tag($0) } }
                            .pickerStyle(.segmented).labelsHidden().fixedSize()
                    }
                }
                Chart(spend) { m in
                    BarMark(x: .value(L("Month"), m.month, unit: .month), y: .value(L("Amount"), m.amount.doubleValue))
                        .foregroundStyle(NX.series(0))
                        .cornerRadius(3)
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { v in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(NX.hairline)
                        AxisValueLabel { if let d = v.as(Double.self) { Text(NXFormat.currency(Decimal(d), code: currency)).font(.system(size: 10)) } }
                    }
                }
                .chartXAxis { AxisMarks(values: .stride(by: .month, count: 2)) { _ in AxisValueLabel(format: .nxDateTime.month(.abbreviated)).font(.system(size: 10)) } }
                .frame(height: 200)
            }
        }
    }

    private func categoryCard(currency: String, now: Date) -> some View {
        let cats = SubscriptionMath.byCategory(store.subscriptions, currency: currency, now: now)
        let names = cats.map(\.category)
        return Card {
            VStack(alignment: .leading, spacing: NX.Space.m) {
                CardHeader(L("By category"), symbol: "chart.pie", subtitle: L("Monthly equivalent in %@", currency))
                if cats.isEmpty {
                    Text(L("No active subscriptions in %@.", currency)).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
                } else {
                    Chart(cats, id: \.category) { c in
                        SectorMark(angle: .value(L("Amount"), c.monthly.doubleValue), innerRadius: .ratio(0.62), angularInset: 1.5)
                            .foregroundStyle(by: .value(L("Category"), c.category))
                            .cornerRadius(3)
                    }
                    .chartForegroundStyleScale(domain: names, range: names.indices.map { NX.series($0) })
                    .chartLegend(.hidden)
                    .frame(height: 140)
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(cats.enumerated()), id: \.offset) { i, c in
                            HStack {
                                RoundedRectangle(cornerRadius: 2).fill(NX.series(i)).frame(width: 10, height: 10)
                                Text(c.category).font(NX.Font.callout)
                                Spacer()
                                Text(NXFormat.currency(c.monthly, code: currency)).font(NX.Font.callout).monospacedDigit()
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: Table

    private func tableCard(now: Date) -> some View {
        let items = store.subscriptions.filter { s in
            query.isEmpty || [s.name,s.currency,s.plan,s.category].contains { $0.localizedCaseInsensitiveContains(query) }
        }.sorted { a,b in
            if order == 1 { return SubscriptionMath.nextRenewal(a,now:now) < SubscriptionMath.nextRenewal(b,now:now) }
            if order == 2 { return a.currency == b.currency ? a.price > b.price : a.currency < b.currency }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
        return Card(padding: 0) {
            VStack(alignment: .leading, spacing: 0) {
                CardHeader(L("All subscriptions"), symbol: "list.bullet") {
                    if let s = items.first(where: { $0.id == selection }) {
                        Button(L("Edit…")) { editing = s }
                    }
                    Picker("",selection:$order) {
                        Text(L("Name")).tag(0)
                        Text(L("Next renewal")).tag(1)
                        Text(L("Currency")).tag(2)
                    }.labelsHidden().frame(width:145)
                }.padding(NX.Space.l)
                Table(items, selection: $selection) {
                    TableColumn(L("Service")) { s in
                        HStack(spacing: 8) {
                            IconTile(symbol: s.symbol, color: NX.tint(s.tint), size: 22)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(s.name).font(NX.Font.bodyMedium)
                                if !s.plan.isEmpty { Text(s.plan).font(NX.Font.caption).foregroundStyle(NX.textSecondary) }
                            }
                        }
                    }.width(min: 180, ideal: 220)
                    TableColumn(L("Price")) { s in Text(s.currency + " " + s.price.formatted(.number.precision(.fractionLength(2)))).monospacedDigit() }.width(135)
                    TableColumn(L("Cycle")) { s in Text(s.cycle.title) }.width(min: 70, ideal: 90)
                    TableColumn(L("Per month")) { s in Text(NXFormat.currency(SubscriptionMath.monthlyCost(s), code: s.currency)).monospacedDigit().foregroundStyle(NX.textSecondary) }.width(90)
                    TableColumn(L("Next renewal")) { s in Text(NXFormat.day(SubscriptionMath.nextRenewal(s, now: now))) }.width(90)
                    TableColumn(L("Auto")) { s in Image(systemName: s.autoRenew ? "checkmark" : "minus").foregroundStyle(s.autoRenew ? NX.good : NX.textTertiary) }.width(40)
                    TableColumn(L("Category"), value: \.category).width(min: 90, ideal: 110)
                    TableColumn(L("Payment")) { s in Text(s.paymentNote).foregroundStyle(NX.textSecondary).lineLimit(1) }
                }
                .contextMenu(forSelectionType: UUID.self) { ids in
                    if let id = ids.first, let s = store.subscriptions.first(where: { $0.id == id }) {
                        Button(L("Edit…")) { editing = s }
                        Button(L("Delete"), role: .destructive) { store.delete(id) }
                    }
                } primaryAction: { ids in
                    if let id = ids.first, let s = store.subscriptions.first(where: { $0.id == id }) { editing = s }
                }
                .frame(height: min(420, CGFloat(store.subscriptions.count) * 34 + 40))
            }
        }
    }
}

// MARK: - Editor

struct SubscriptionEditor: View {
    @State var subscription: Subscription
    var isNew: Bool
    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss
    @State private var priceText = ""
    @State private var cycleKind = 1
    @State private var customDays = 30
    @State private var hasEnd = false
    @State private var remindersText = ""
    @State private var error: String?

    static let symbols = ["app.badge", "creditcard", "cloud", "server.rack", "externaldrive.connected.to.line.below", "sparkles", "chevron.left.forwardslash.chevron.right",
                          "paintbrush.pointed", "books.vertical", "book.closed", "music.note", "play.tv", "globe", "lock.shield", "envelope", "gamecontroller"]

    init(subscription: Subscription, isNew: Bool) {
        _subscription = State(initialValue: subscription)
        self.isNew = isNew
        _priceText = State(initialValue: subscription.price == 0 && isNew ? "" : "\(subscription.price)")
        _hasEnd = State(initialValue: subscription.endDate != nil)
        _remindersText = State(initialValue: subscription.reminderDays.map(String.init).joined(separator: ", "))
        switch subscription.cycle {
        case .weekly: _cycleKind = State(initialValue: 0)
        case .monthly: _cycleKind = State(initialValue: 1)
        case .quarterly: _cycleKind = State(initialValue: 2)
        case .semiannual: _cycleKind = State(initialValue: 3)
        case .yearly: _cycleKind = State(initialValue: 4)
        case .customDays(let d): _cycleKind = State(initialValue: 5); _customDays = State(initialValue: d)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section(L("Service")) {
                    if isNew {
                        Menu(L("Service template · enter your actual price")) {
                            ForEach(["Claude", "ChatGPT", "Gemini", "GitHub Copilot", L("Custom")], id: \.self) { name in
                                Button(name) {
                                    subscription.name = name == L("Custom") ? "" : name
                                    subscription.symbol = name == "GitHub Copilot" ? "chevron.left.forwardslash.chevron.right" : "sparkles"
                                }
                            }
                        }
                    }
                    TextField(L("Name"), text: $subscription.name)
                    TextField(L("Plan"), text: $subscription.plan)
                    TextField(L("Category"), text: $subscription.category)
                    LabeledContent(L("Icon")) {
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(28), spacing: 6), count: 8), spacing: 6) {
                            ForEach(Self.symbols, id: \.self) { sym in
                                Image(systemName: sym).frame(width: 26, height: 26)
                                    .background(subscription.symbol == sym ? NX.selection : NX.track, in: RoundedRectangle(cornerRadius: 6))
                                    .onTapGesture { subscription.symbol = sym }
                            }
                        }
                    }
                    LabeledContent(L("Colour")) {
                        HStack(spacing: 6) {
                            ForEach(NodeTint.allCases, id: \.self) { t in
                                Circle().fill(NX.tint(t)).frame(width: 16, height: 16)
                                    .overlay(Circle().strokeBorder(.white, lineWidth: subscription.tint == t ? 2 : 0))
                                    .onTapGesture { subscription.tint = t }
                            }
                        }
                    }
                }
                Section(L("Billing")) {
                    Picker(L("Currency"), selection: $subscription.currency) {
                        ForEach(MoneyInput.codes + (MoneyInput.codes.contains(subscription.currency) ? [] : [subscription.currency]), id: \.self) { code in
                            let name = container.settings.language.locale.localizedString(forCurrencyCode: code) ?? code
                            Text("\(code) — \(name) \(MoneyInput.symbols[code] ?? "")").tag(code)
                        }
                    }.onChange(of: subscription.currency) { error = nil }
                    TextField(L("Price"), text: $priceText, prompt: Text("19.99 / 499,99"))
                        .monospacedDigit().onChange(of: priceText) { error = nil }
                    Picker(L("Cycle"), selection: $cycleKind) {
                        Text(L("Weekly")).tag(0); Text(L("Monthly")).tag(1); Text(L("Quarterly")).tag(2)
                        Text(L("Every 6 months")).tag(3); Text(L("Yearly")).tag(4); Text(L("Custom…")).tag(5)
                    }
                    if cycleKind == 5 { Stepper(L("Every %@ days", customDays), value: $customDays, in: 1...3_650) }
                    DatePicker(L("Start date"), selection: $subscription.startDate, displayedComponents: .date)
                    DatePicker(L("Next renewal"), selection: $subscription.nextRenewal, displayedComponents: .date)
                    Toggle(L("Auto-renews"), isOn: $subscription.autoRenew)
                    Toggle(L("Has end date"), isOn: $hasEnd)
                    if hasEnd { DatePicker(L("End date"), selection: Binding(get: { subscription.endDate ?? .now }, set: { subscription.endDate = $0 }), displayedComponents: .date) }
                    TextField(L("Payment note"), text: $subscription.paymentNote, prompt: Text(L("e.g. personal card (no numbers)")))
                }
                Section(L("Reminders")) {
                    TextField(L("Days before renewal"), text: $remindersText, prompt: Text("7, 1"))
                    Toggle(L("Active"), isOn: $subscription.isActive)
                }
                if subscription.priceHistory.count > 1 {
                    Section(L("Price history")) {
                        Chart(subscription.priceHistory.filter { $0.currency == nil || $0.currency == subscription.currency }.sorted { $0.date < $1.date }) { p in
                            LineMark(x: .value(L("Date"), p.date), y: .value(L("Price"), p.amount.doubleValue))
                                .interpolationMethod(.stepEnd)
                                .foregroundStyle(NX.series(0))
                            PointMark(x: .value(L("Date"), p.date), y: .value(L("Price"), p.amount.doubleValue))
                                .foregroundStyle(NX.series(0)).symbolSize(30)
                        }
                        .frame(height: 100)
                        ForEach(subscription.priceHistory.sorted { $0.date > $1.date }) { p in
                            LabeledContent(NXFormat.day(p.date), value: NXFormat.currency(p.amount, code: p.currency ?? subscription.currency))
                        }
                    }
                }
                Section { TextField(L("Notes"), text: $subscription.notes, axis: .vertical).lineLimit(2...4) }
            }
            .formStyle(.grouped)
            if let error { Text(error).foregroundStyle(NX.critical).font(NX.Font.callout).padding(.horizontal, 20).frame(maxWidth: .infinity, alignment: .leading) }
            HStack {
                if !isNew { Button(L("Delete"), role: .destructive) { container.workspace.subscriptions.delete(subscription.id); dismiss() } }
                Spacer()
                Button(L("Cancel"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? L("Add Subscription") : L("Save")) { save() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
            .padding(16)
        }
        .frame(width: 540, height: min(730, (NSScreen.main?.visibleFrame.height ?? 820) - 95))
    }

    private func save() {
        var s = subscription
        guard let price = MoneyInput.parse(priceText, code: s.currency) else {
            error = L("Check the currency and enter a nonnegative amount with up to two decimals, e.g. 1299.50 or 1299,50.")
            return
        }
        s.price = price
        s.cycle = [BillingCycle.weekly, .monthly, .quarterly, .semiannual, .yearly, .customDays(customDays)][cycleKind]
        if !hasEnd { s.endDate = nil } else if s.endDate == nil { s.endDate = .now }
        s.reminderDays = remindersText.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        do {
            try container.workspace.subscriptions.upsert(s)
            dismiss()
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

struct ExchangeRatesEditor: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss
    @State private var base = "USD"
    @State private var rows: [(code: String, rate: String)] = []
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("Exchange rates")).font(NX.Font.sectionTitle)
                Text(L("Enter rates yourself; NEXUS never downloads them. Converted totals are labelled as estimates."))
                    .font(NX.Font.callout).foregroundStyle(NX.textSecondary)
            }
            .padding(20)
            Form {
                TextField(L("Base currency"), text: $base)
                ForEach(rows.indices, id: \.self) { i in
                    HStack {
                        Text("1 \(rows[i].code) =").frame(width: 70, alignment: .leading)
                        TextField("", text: Binding(get: { rows[i].rate }, set: { rows[i].rate = $0 }))
                        Text(base).foregroundStyle(NX.textSecondary)
                    }
                }
            }
            .formStyle(.grouped)
            if let error { Text(error).foregroundStyle(NX.critical).font(NX.Font.callout).padding(.horizontal, 20) }
            HStack {
                Spacer()
                Button(L("Cancel"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Save")) { save() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
            .padding(16)
        }
        .frame(width: 420, height: 460)
        .onAppear {
            let r = container.settings.exchangeRates
            base = r.baseCurrency
            let codes = Set(container.workspace.subscriptions.subscriptions.map(\.currency)).subtracting([r.baseCurrency]).sorted()
            rows = codes.map { ($0, r.rates[$0].map { "\($0)" } ?? "") }
        }
    }

    private func save() {
        do {
            let b = try InputValidator.currencyCode(base)
            var rates: [String: Decimal] = [:]
            for row in rows where !row.rate.isEmpty {
                guard let d = Decimal(string: row.rate, locale: Locale(identifier: "en_US_POSIX")), d > 0 else { throw ValidationError.outOfRange(row.code) }
                rates[row.code] = d
            }
            container.settingsStore.update { $0.exchangeRates = ExchangeRates(baseCurrency: b, rates: rates, updatedAt: .now) }
            dismiss()
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription
        }
    }
}
