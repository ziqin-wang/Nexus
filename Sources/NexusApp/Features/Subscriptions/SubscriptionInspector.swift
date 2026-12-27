import SwiftUI
import NexusCore

/// Everything about one subscription, edited in place.
struct SubscriptionInspector: View {
    var subscription: Subscription
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router
    @Environment(ToastCenter.self) private var toasts
    @State private var editingPrice = false

    private var store: SubscriptionStore { container.workspace.subscriptions }
    private var s: Subscription { subscription }

    var body: some View {
        let status = s.status(now: container.now)
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header(status)
                actions(status)
                money
                properties(status)
                history
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 18)
        }
        .scrollContentBackground(.hidden)
    }

    @discardableResult
    private func save(price: SubscriptionStore.PriceEdit = .change(), _ change: (inout Subscription) -> Void) -> Bool {
        guard var copy = store.subscription(s.id) else { return false }
        change(&copy)
        do { try store.upsert(copy, price: price); return true } catch { toasts.fail(error); return false }
    }

    // MARK: Header

    private func header(_ status: SubscriptionStatus) -> some View {
        VStack(alignment: .leading, spacing: NX.Space.m) {
            HStack(alignment: .top, spacing: NX.Space.m) {
                Menu {
                    ForEach(NodeTint.allCases, id: \.self) { t in
                        Button { save { $0.tint = t } } label: { Label { Text(L(t.rawValue.capitalized)) } icon: { Image(systemName: t == s.tint ? "checkmark.circle.fill" : "circle.fill").foregroundStyle(NX.tint(t)) } }
                    }
                } label: { Monogram(name: s.name, color: s.color, size: 36) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                    .help(L("Colour")).accessibilityLabel(L("Colour"))
                VStack(alignment: .leading, spacing: 0) {
                    InlineText(placeholder: L("Service name"), value: s.name, font: NX.Font.sectionTitle) { text in save { $0.name = text } }
                    InlineText(placeholder: L("Plan"), value: s.plan, font: NX.Font.callout) { text in save { $0.plan = text } }.foregroundStyle(NX.textSecondary)
                }
                Menu { SubscriptionActions(subscription: s) } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).tint(NX.textSecondary).menuIndicator(.hidden).fixedSize().accessibilityLabel(L("Actions"))
                InspectorCloseButton { router.subscriptions.selection = nil }
            }
            HStack(spacing: 6) {
                StatusPill(tone: status.tone, text: status.title, symbol: status.symbol)
                Text("·").foregroundStyle(NX.textTertiary)
                Text(sentence(status)).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
            }
        }
    }

    private func sentence(_ status: SubscriptionStatus) -> String {
        let next = SubscriptionMath.nextRenewal(s, now: container.now), price = NXFormat.currency(s.myPrice, code: s.currency)
        switch status {
        case .active: return s.autoRenew ? L("%@ on %@", price, NXFormat.due(next)) : L("expires %@", NXFormat.due(next))
        case .trial: return L("free until %@", NXFormat.due(next))
        case .overdue: return NXFormat.due(next)
        case .paused: return s.pausedAt.map { L("since %@", NXFormat.day($0)) } ?? L("no charges")
        case .cancelled: return L("usable until %@", s.endDate.map { NXFormat.due($0) } ?? "—")
        case .ended: return s.endDate.map(NXFormat.fullDay) ?? "—"
        }
    }

    /// The sensible next steps for this state; everything else is in the menu.
    private func actions(_ status: SubscriptionStatus) -> some View {
        HStack(spacing: 8) {
            switch status {
            case _ where status == .overdue || (status == .active && !s.autoRenew):
                Button(L("Renewed")) { act(L("%@ renewed", s.name)) { store.renew(s.id) } }.buttonStyle(.borderedProminent)
                Button(L("Not Renewing")) { act(L("%@ marked as cancelled", s.name)) { store.cancel(s.id) } }
            case .active, .trial, .overdue:
                if let url = s.url.flatMap(URL.init(string:)) { Button(L("Manage")) { NSWorkspace.shared.open(url) }.help(url.absoluteString) }
                Button(L("I Cancelled It")) { act(L("%@ marked as cancelled", s.name)) { store.cancel(s.id) } }
                    .help(L("Records the cancellation. Cancel with the service itself first."))
            case .paused, .cancelled, .ended:
                Button(L("Resume")) { act(L("%@ is running again", s.name)) { store.resume(s.id) } }.buttonStyle(.borderedProminent)
            }
        }
    }

    private func act(_ message: String, _ change: () -> Subscription?) {
        let store = self.store
        if let before = change() { toasts.show(message) { store.restore(before) } }
    }

    // MARK: Money

    private var money: some View {
        let payments = SubscriptionMath.paidSoFar(s, now: container.now)
        let paid = Dictionary(grouping: payments, by: \.currency).map { NXFormat.currency($0.value.map { s.mine($0.amount) }.reduce(0, +), code: $0.key) }.sorted().joined(separator: " + ")
        return VStack(alignment: .leading, spacing: NX.Space.m) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(NXFormat.currency(s.price, code: s.currency)).font(NX.Font.metricL)
                Text(s.cycle.title).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
                Spacer(minLength: 0)
                Button(L("Edit")) { editingPrice = true }.buttonStyle(.quiet)
                    .popover(isPresented: $editingPrice, arrowEdge: .leading) {
                        PriceEditor(subscription: s) { edit, change in
                            if save(price: edit, change) { editingPrice = false }
                        }
                        .panelSurface()
                    }
            }
            HStack(alignment: .top, spacing: NX.Space.l) {
                if s.share != nil { figure(L("My share"), NXFormat.currency(s.myPrice, code: s.currency)) }
                figure(L("Per year"), NXFormat.currency(SubscriptionMath.yearlyCost(s), code: s.currency))
                figure(L("Paid so far"), paid.isEmpty ? "—" : paid)
            }
            value
        }
        .padding(NX.Space.m)
        .background(NX.surface, in: RoundedRectangle(cornerRadius: NX.Radius.medium, style: .continuous))
    }

    private func figure(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
            Text(value).font(NX.Font.callout).monospacedDigit().lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// For AI plans whose use is measured on this Mac: what the same use would cost through the API.
    @ViewBuilder private var value: some View {
        let name = s.name.lowercased()
        let tools: Set<LocalSource> = name.contains("claude") ? [.claude, .cowork] : ["chatgpt", "openai", "codex"].contains(where: name.contains) ? [.codex]
            : ["gemini", "google ai", "antigravity"].contains(where: name.contains) ? [.gemini, .antigravity] : []
        if !tools.isEmpty, container.settings.isEnabled(.aiUsage), container.usage.hasStatistics {
            let used = UsageDashboard(container.usage.snapshot, range: .days30, tools: tools, now: container.now)
            let money = used.totals.cost > 0 ? UsageMoney(used, container.settings, in: s.currency) : nil
            let notes = [NXFormat.estimate(used.totals).map { L("plus %@ estimated", $0) }, money.map(\.explanation)].compactMap { $0 }
            Divider()
            HStack(alignment: .firstTextBaseline) {
                Text(L("Used in 30 days, at API prices")).foregroundStyle(NX.textSecondary)
                Spacer()
                if let money { Text(money.text).foregroundStyle(NX.textTertiary).monospacedDigit() }
                Text(NXFormat.cost(used.totals)).monospacedDigit()
            }
            .font(NX.Font.callout)
            .help(([L("What the %@ use measured on this Mac would have cost through the API. An estimate, not a bill.", listed(used.sources.map(\.rawValue)))] + notes).joined(separator: "\n"))
        }
    }

    // MARK: Properties

    private func properties(_ status: SubscriptionStatus) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if status.isCurrent {
                PropertyRow(status == .trial ? L("Trial ends") : s.autoRenew ? L("Next charge") : L("Expires")) {
                    HStack(spacing: 6) {
                        day(SubscriptionMath.nextRenewal(s, now: container.now)) { d in save { $0.nextRenewal = d; if $0.status(now: container.now) == .trial { $0.trialEnds = d } } }
                        if status == .trial { Button(L("End Trial")) { act(L("%@ is paid from today", s.name)) { store.endTrial(s.id) } }.buttonStyle(.quiet).help(L("The first charge is made today")) }
                    }
                }
                PropertyRow(L("Auto-renew")) { Toggle("", isOn: Binding(get: { s.autoRenew }, set: { v in save { $0.autoRenew = v } })).labelsHidden().toggleStyle(.switch).controlSize(.mini) }
            }
            if status == .cancelled || status == .ended, let end = s.endDate {
                PropertyRow(L("Usable until")) { day(end) { d in save { $0.endDate = d } } }
            }
            PropertyRow(L("Shared by")) { shareMenu }
            PropertyRow(L("Remind me")) { reminderMenu }
            PropertyRow(L("Category")) {
                Menu(L(s.category)) {
                    ForEach(categories, id: \.self) { c in Button(L(c)) { save { $0.category = c } } }
                }
                .valueMenu()
            }
            text(L("Paid with"), L("e.g. Visa ··42, WeChat Pay"), s.paymentNote) { $0.paymentNote = $1 }
            text(L("Account"), L("e-mail or user name"), s.account ?? "") { $0.account = $1 }
            text(L("Website"), "example.com/account", s.url ?? "") { $0.url = $1 }
            PropertyRow(L("Started")) { day(s.startDate) { d in save { $0.startDate = d } } }
            text(L("Notes"), L("Anything worth remembering"), s.notes, multiline: true) { $0.notes = $1 }
        }
    }

    private var categories: [String] {
        let used = store.categories
        return used + ServiceCatalog.categories.filter { c in !used.contains(c) && !used.contains(L(c)) }
    }

    private func text(_ label: String, _ placeholder: String, _ value: String, multiline: Bool = false, _ set: @escaping (inout Subscription, String) -> Void) -> some View {
        PropertyRow(label) { InlineText(placeholder: placeholder, value: value, font: NX.Font.callout, multiline: multiline) { text in save { set(&$0, text) } } }
    }

    private func day(_ date: Date, _ set: @escaping (Date) -> Void) -> some View {
        DatePicker("", selection: Binding(get: { date }, set: { set(Calendar.current.startOfDay(for: $0)) }), displayedComponents: .date)
            .labelsHidden().datePickerStyle(.field).controlSize(.small).fixedSize()
    }

    private var shareMenu: some View {
        let title: String = switch s.share {
        case .split(let n): LP("%@ person", "%@ people", n)
        case .fixed: L("Fixed share")
        case nil: L("Just me")
        }
        return Menu(title) {
            Button(L("Just me")) { save { $0.share = nil } }
            ForEach(2...6, id: \.self) { n in Button(LP("%@ person", "%@ people", n)) { save { $0.share = .split(n) } } }
        }
        .valueMenu()
    }

    private var reminderMenu: some View {
        let title = s.reminderDays.isEmpty ? L("Never") : s.reminderDays.sorted(by: >).map(Self.lead).joined(separator: L(", "))
        return Menu(title) {
            ForEach([30, 14, 7, 3, 1, 0], id: \.self) { d in
                Toggle(Self.lead(d), isOn: Binding(get: { s.reminderDays.contains(d) }, set: { on in save { $0.reminderDays = on ? $0.reminderDays + [d] : $0.reminderDays.filter { $0 != d } } }))
            }
        }
        .valueMenu()
    }

    static func lead(_ days: Int) -> String { days == 0 ? L("on the day") : LP("%@ day before", "%@ days before", days) }

    // MARK: History

    @ViewBuilder private var history: some View {
        let points = s.priceHistory.sorted { $0.date > $1.date }
        if points.count > 1 {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("Price History")).font(NX.Font.captionMedium).foregroundStyle(NX.textSecondary)
                ForEach(Array(points.enumerated()), id: \.offset) { i, p in
                    HStack {
                        Text(NXFormat.fullDay(p.date)).foregroundStyle(NX.textSecondary)
                        if p.date > .now { TagChip(text: L("upcoming")) }
                        Spacer()
                        if i + 1 < points.count, points[i + 1].amount != 0, points[i + 1].currency == p.currency {
                            Text(NXFormat.signedPercent(((p.amount - points[i + 1].amount) / points[i + 1].amount).doubleValue)).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
                        }
                        Text(NXFormat.currency(p.amount, code: p.currency ?? s.currency))
                    }
                    .font(NX.Font.callout).monospacedDigit()
                }
            }
        }
    }
}

/// Price, currency and cycle together. A different amount is either a new price from some day on,
/// or a typing mistake to be corrected; the history differs, so it asks.
private struct PriceEditor: View {
    var subscription: Subscription
    var save: (SubscriptionStore.PriceEdit, @escaping (inout Subscription) -> Void) -> Void
    @State private var text = ""
    @State private var currency = "USD"
    @State private var cycle = BillingCycle.monthly
    @State private var correcting = false
    @State private var from = Date()

    var body: some View {
        let amount = MoneyInput.parse(text, code: currency)
        VStack(alignment: .leading, spacing: NX.Space.m) {
            HStack {
                TextField("0.00", text: $text).textFieldStyle(.roundedBorder).frame(width: 90).onSubmit { commit(amount) }
                CurrencyMenu(code: $currency)
            }
            CyclePicker(cycle: $cycle)
            if let amount, amount != subscription.price || currency != subscription.currency || cycle != subscription.cycle {
                Picker("", selection: $correcting) {
                    Text(cycle == subscription.cycle ? L("The price changed") : L("The plan changed")).tag(false)
                    Text(L("It was entered wrong")).tag(true)
                }
                .pickerStyle(.radioGroup).labelsHidden()
                // Another cycle starts with the next charge; only a price can have changed on some other day.
                if !correcting, cycle == subscription.cycle { DatePicker(L("Since"), selection: $from, displayedComponents: .date).datePickerStyle(.field).fixedSize() }
            }
            HStack {
                Spacer()
                Button(L("Save")) { commit(amount) }.buttonStyle(.borderedProminent).disabled(amount == nil)
            }
        }
        .padding(NX.Space.l)
        .frame(width: 270)
        .onAppear {
            text = "\(subscription.price)"
            currency = subscription.currency
            cycle = subscription.cycle
        }
    }

    private func commit(_ amount: Decimal?) {
        guard let amount else { return }
        let today = Calendar.current.isDateInToday(from) || cycle != subscription.cycle
        let (code, every) = (currency, cycle)
        save(correcting ? .correction : .change(from: today ? nil : Calendar.current.startOfDay(for: from))) {
            $0.price = amount
            $0.currency = code
            $0.cycle = every
        }
    }
}

struct CyclePicker: View {
    @Binding var cycle: BillingCycle

    var body: some View {
        HStack {
            Picker(L("Billing"), selection: Binding(get: { kind }, set: { i in cycle = i < BillingCycle.presets.count ? BillingCycle.presets[i] : .customDays(30) })) {
                ForEach(Array(BillingCycle.presets.enumerated()), id: \.offset) { i, c in Text(c.title).tag(i) }
                Text(L("Every … days")).tag(BillingCycle.presets.count)
            }
            .labelsHidden().fixedSize()
            if case .customDays(let n) = cycle {
                TextField("", value: Binding(get: { n }, set: { cycle = .customDays(min(3_650, max(1, $0))) }), format: .number.grouping(.never)).textFieldStyle(.roundedBorder).frame(width: 54)
                Text(L("days")).foregroundStyle(NX.textSecondary)
            }
        }
    }

    private var kind: Int { BillingCycle.presets.firstIndex(of: cycle) ?? BillingCycle.presets.count }
}
