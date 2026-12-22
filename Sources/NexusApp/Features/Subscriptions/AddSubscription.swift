import SwiftUI
import NexusCore

/// One line, understood while it is typed. What was read is shown below and can be corrected;
/// everything else is edited later in the inspector. Several lines become a list to import.
struct AddSubscriptionSheet: View {
    @Environment(AppContainer.self) private var container
    @Environment(Router.self) private var router
    @Environment(ToastCenter.self) private var toasts
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var price: String?
    @State private var currency: String?
    @State private var cycle: BillingCycle?
    @State private var date: Date?
    @State private var skipped = Set<Int>()
    @FocusState private var focused: Bool

    private var store: SubscriptionStore { container.workspace.subscriptions }

    /// What most subscriptions are paid in.
    private var defaultCurrency: String {
        Dictionary(grouping: store.subscriptions, by: \.currency).max { ($0.value.count, $1.key) < ($1.value.count, $0.key) }?.key ?? container.settings.exchangeRates.baseCurrency
    }

    var body: some View {
        let lines = SubscriptionCapture.lines(text, defaultCurrency: defaultCurrency, now: .now)
        VStack(alignment: .leading, spacing: NX.Space.l) {
            Text(L("Add subscription")).font(NX.Font.sectionTitle)
            TextField(L("ChatGPT Plus 20 USD on the 26th"), text: $text, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 17)).lineLimit(1...6).focused($focused)
                .padding(.horizontal, 12).padding(.vertical, 10)
                .background(NX.track.opacity(0.6), in: RoundedRectangle(cornerRadius: NX.Radius.medium, style: .continuous))
                .onSubmit { lines.count > 1 ? importAll(lines) : add(lines.first) }
            if lines.count > 1 {
                list(lines)
            } else if let one = lines.first {
                suggestions(one)
                form(one)
            } else {
                examples
            }
            HStack {
                Spacer()
                Button(L("Cancel"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                if lines.count > 1 {
                    let n = ready(lines).count
                    Button(LP("Add %@ Subscription", "Add %@ Subscriptions", n)) { importAll(lines) }.buttonStyle(.borderedProminent).disabled(n == 0)
                } else {
                    Button(L("Add")) { add(lines.first) }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .disabled(lines.first.map { $0.name.isEmpty || amount($0) == nil } ?? true)
                }
            }
        }
        .padding(20)
        .frame(width: 500)
        .panelSurface()
        .takesFocus($focused)
    }

    // MARK: Nothing typed

    private var examples: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L("For example")).font(NX.Font.caption).foregroundStyle(NX.textTertiary)
            ForEach([L("iCloud+ 200GB ¥21 on the 8th"), L("Notion free for 14 days, then 10 USD a month"), L("Domain name 85 CNY a year, not renewing")], id: \.self) { line in
                Button { text = line; focused = true } label: { Text(line).foregroundStyle(NX.textSecondary) }.buttonStyle(.quiet).padding(.leading, -7)
            }
            Text(L("Paste several lines to add them all at once.")).font(NX.Font.callout).foregroundStyle(NX.textTertiary).padding(.top, 4)
        }
    }

    // MARK: One subscription

    @ViewBuilder private func suggestions(_ one: SubscriptionCapture) -> some View {
        let found = one.service == nil && one.price == nil ? ServiceCatalog.suggestions(text, limit: 4) : []
        if !found.isEmpty {
            HStack(spacing: 6) {
                ForEach(found) { s in
                    Button(s.name) { text = s.name + " "; focused = true }.buttonStyle(.quiet).background(NX.track.opacity(0.6), in: RoundedRectangle(cornerRadius: NX.Radius.small, style: .continuous))
                }
            }
        }
    }

    private func form(_ one: SubscriptionCapture) -> some View {
        let known = store.subscriptions.first { $0.name.caseInsensitiveCompare(one.name) == .orderedSame && $0.status(now: .now).isCurrent }
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                Monogram(name: one.name.isEmpty ? "?" : one.name, color: one.subscription().color)
                VStack(alignment: .leading, spacing: 1) {
                    Text(one.name.isEmpty ? L("Service name") : one.name).font(NX.Font.bodyMedium).foregroundStyle(one.name.isEmpty ? NX.textTertiary : NX.textPrimary)
                    Text([one.plan, L(one.service?.category ?? "Other")].filter { !$0.isEmpty }.joined(separator: " · ")).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
                }
                .lineLimit(1)
            }
            .padding(.bottom, 6)
            PropertyRow(L("Price")) {
                HStack(spacing: 6) {
                    TextField("0.00", text: Binding(get: { price ?? one.price.map { "\($0)" } ?? "" }, set: { price = $0 })).textFieldStyle(.roundedBorder).frame(width: 90)
                    CurrencyMenu(code: Binding(get: { currency ?? one.currency }, set: { currency = $0 }))
                    if case .split(let n) = one.share { Text(LP("split between %@ person", "split between %@ people", n)).foregroundStyle(NX.textSecondary) }
                }
            }
            PropertyRow(L("Billing")) { CyclePicker(cycle: Binding(get: { cycle ?? one.cycle }, set: { cycle = $0 })) }
            PropertyRow(one.trialEnds != nil ? L("Trial ends") : one.autoRenew ? L("Next charge") : L("Expires")) {
                DatePicker("", selection: Binding(get: { next(one) }, set: { date = Calendar.current.startOfDay(for: $0) }), displayedComponents: .date)
                    .labelsHidden().datePickerStyle(.field).fixedSize()
            }
            if let known {
                Text(L("You already have %@ at %@.", known.name, NXFormat.currency(known.price, code: known.currency))).font(NX.Font.callout).foregroundStyle(NX.textSecondary).padding(.top, 4)
            }
        }
    }

    private func amount(_ one: SubscriptionCapture) -> Decimal? { price.map { MoneyInput.parse($0, code: currency ?? one.currency) } ?? one.price }

    private func next(_ one: SubscriptionCapture) -> Date {
        if let date { return date }
        if let cycle, !one.hasDate, one.trialEnds == nil { return cycle.advance(Calendar.current.startOfDay(for: .now)) }
        return one.nextRenewal
    }

    private func add(_ one: SubscriptionCapture?) {
        guard let one, !one.name.isEmpty, let amount = amount(one) else { return }
        var s = one.subscription(existing: store.categories)
        s.price = amount
        s.currency = currency ?? s.currency
        s.cycle = cycle ?? s.cycle
        s.nextRenewal = next(one)
        if date != nil {
            if s.trialEnds != nil { s.trialEnds = s.nextRenewal } else { s.startDate = min(s.startDate, s.cycle.advance(s.nextRenewal, by: -1)) }
        }
        do {
            try store.upsert(s)
            router.openSubscription(s.id)
            toasts.show(L("Added %@", s.name))
            dismiss()
        } catch { toasts.fail(error) }
    }

    // MARK: A list

    private func ready(_ lines: [SubscriptionCapture]) -> [SubscriptionCapture] {
        lines.enumerated().filter { !skipped.contains($0.offset) && usable($0.element) }.map(\.element)
    }

    private func usable(_ one: SubscriptionCapture) -> Bool { !one.name.isEmpty && one.price != nil }

    private func list(_ lines: [SubscriptionCapture]) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(Array(lines.enumerated()), id: \.offset) { i, one in
                    HStack(spacing: 10) {
                        Toggle("", isOn: Binding(get: { usable(one) && !skipped.contains(i) }, set: { if $0 { skipped.remove(i) } else { skipped.insert(i) } }))
                            .labelsHidden().toggleStyle(.checkbox).disabled(!usable(one)).accessibilityLabel(one.name)
                        Text(one.name.isEmpty ? "—" : one.name).font(NX.Font.body)
                        if !one.plan.isEmpty { Text(one.plan).foregroundStyle(NX.textSecondary) }
                        Spacer(minLength: 8)
                        if let price = one.price {
                            Text("\(NXFormat.currency(price, code: one.currency)) · \(one.cycle.title)").foregroundStyle(NX.textSecondary).monospacedDigit()
                            Text(NXFormat.due(one.nextRenewal)).foregroundStyle(NX.textTertiary).frame(width: 88, alignment: .trailing)
                        } else {
                            Text(L("No price found")).foregroundStyle(NX.warning)
                        }
                    }
                    .font(NX.Font.callout).lineLimit(1)
                    .frame(height: 30)
                }
            }
        }
        .frame(maxHeight: 260)
        .fixedSize(horizontal: false, vertical: lines.count < 9)
    }

    private func importAll(_ lines: [SubscriptionCapture]) {
        var added: [Subscription] = [], failed = 0
        for one in ready(lines) {
            let s = one.subscription(existing: store.categories)
            do { try store.upsert(s); added.append(s) } catch { failed += 1 }
        }
        guard !added.isEmpty else { return }
        let store = self.store
        let message = LP("%@ subscription added", "%@ subscriptions added", added.count)
        toasts.show(failed == 0 ? message : message + L(", ") + L("%@ could not be read", "\(failed)")) { for s in added { store.delete(s.id) } }
        router.subscriptions.view = .list
        dismiss()
    }
}
