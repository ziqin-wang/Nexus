import NexusCore
import SwiftUI

/// Prices tab: what each model costs, where that figure comes from, and how it stays current.
struct UsagePrices: View {
  let store: LocalUsageStore
  let prices: PriceUpdater
  @Environment(AppContainer.self) private var container
  @State private var editing: String?

  var body: some View {
    let data = store.snapshot
    VStack(alignment: .leading, spacing: 28) {
      updates(data)
      VStack(alignment: .leading, spacing: 0) {
        SectionTitle(title: L("Models You Use"), detail: L("USD per million tokens")) {
          HStack(spacing: 8) {
            Text(L("Past usage")).fixedSize()
            Picker(L("Past usage"), selection: Binding(get: { data.valuation }, set: { store.setValuation($0) })) {
              Text(L("Price at the time")).tag(PriceValuation.atUse)
              Text(L("Price today")).tag(PriceValuation.current)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.small)
          }
          .font(NX.Font.caption).foregroundStyle(NX.textSecondary)
          .help(L("Whether usage from before a price change keeps the price that applied then."))
        }
        let lines = data.priceLines
        if lines.isEmpty {
          Text(L("Models appear here once usage has been recorded.")).font(NX.Font.callout).foregroundStyle(NX.textSecondary).padding(.top, 6)
        } else {
          header
          ForEach(lines, id: \.[0].id) { line in
            PriceRow(row: line[0], sources: line.map(\.source), marks: lines.map(\.count).max() ?? 1, editing: $editing) {
              store.setPrice($0, sources: line.map(\.source), model: line[0].model)
            }
          }
        }
        if let error = store.error { Text(error).font(NX.Font.callout).foregroundStyle(NX.critical).padding(.top, 6) }
      }
      footer(data)
    }
    .frame(maxWidth: 860, alignment: .leading)
    .frame(maxWidth: .infinity)
  }

  private func updates(_ data: UsageSnapshot) -> some View {
    Card {
      HStack(alignment: .center, spacing: NX.Space.l) {
        VStack(alignment: .leading, spacing: 4) {
          Text(L("Keep prices up to date")).font(NX.Font.sectionTitle)
          Text(L("Downloads the public price lists once a day, always whole. Nothing about you or your usage is sent, and the time does not depend on it either."))
            .font(NX.Font.callout).foregroundStyle(NX.textSecondary).fixedSize(horizontal: false, vertical: true)
          HStack(spacing: 6) {
            if prices.updating {
              ProgressView().controlSize(.mini)
              Text(L("Updating prices…"))
            } else if let error = prices.error {
              Image(systemName: Tone.warning.symbol).foregroundStyle(NX.warning)
              Text(error)
            } else if let date = data.pricesUpdated {
              Image(systemName: "checkmark.circle").foregroundStyle(NX.goodText)
              Text(L("Updated %@", NXFormat.relative(date))).help(NXFormat.dateTime(date))
            } else {
              Text(L("Using the prices that came with this version."))
            }
          }
          .font(NX.Font.caption).foregroundStyle(NX.textSecondary).padding(.top, 2)
        }
        Spacer(minLength: 0)
        if prices.automatic {
          Button(L("Update Now")) { prices.update() }.disabled(prices.updating)
        }
        Toggle(L("Keep prices up to date"), isOn: Binding(get: { prices.automatic }, set: { prices.setAutomatic($0) }))
          .toggleStyle(.switch).labelsHidden()
      }
      .padding(4)
    }
  }

  private var header: some View {
    HStack(spacing: NX.Space.m) {
      Text(L("Model")).frame(maxWidth: .infinity, alignment: .leading)
      Text(L("Input")).frame(width: PriceRow.column, alignment: .trailing)
      Text(L("Cache read")).frame(width: PriceRow.column, alignment: .trailing)
      Text(L("Output")).frame(width: PriceRow.column, alignment: .trailing)
      Text(L("Source")).frame(width: PriceRow.origin, alignment: .leading).padding(.leading, NX.Space.l)
    }
    .font(NX.Font.caption).foregroundStyle(NX.textTertiary)
    .padding(.top, NX.Space.s).padding(.bottom, 6)
  }

  private func footer(_ data: UsageSnapshot) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      if !data.withheldPrices.isEmpty {
        Label(L("The public lists state another price for %@. It is used once it is confirmed.", listed(Array(data.withheldPrices.prefix(4))) + (data.withheldPrices.count > 4 ? " …" : "")), systemImage: "hourglass")
          .fixedSize(horizontal: false, vertical: true)
      }
      if let money = UsageMoney(UsageDashboard(data, range: .days30, now: container.now), container.settings) {
        Text(money.explanation).fixedSize(horizontal: false, vertical: true)
      }
      HStack(alignment: .firstTextBaseline, spacing: NX.Space.m) {
        Text(L("A model without a price of its own is estimated from the closest version of the same line and shown apart from the cost. When its price arrives, usage already recorded is priced without reading any log again."))
          .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
        if data.hasImportedPrices { Button(L("Remove Imported Prices")) { store.removeImportedPrices() }.buttonStyle(.quiet) }
        Button(L("Import prices…")) {
          if let url = FilePanels.chooseFile(title: L("Choose local pricing file"), allowedExtensions: ["json"]) { store.importPrices(url) }
        }
        .buttonStyle(.quiet)
      }
    }
    .font(NX.Font.caption).foregroundStyle(NX.textTertiary)
  }
}

private struct PriceRow: View {
  static let column: CGFloat = 70, origin: CGFloat = 184
  let row: UsageModelPrice
  /// The tools that use the model at this price, and the most any line has, so that the names stay in line.
  let sources: [LocalSource], marks: Int
  @Binding var editing: String?
  var save: (CustomPrice?) -> Void

  var body: some View {
    let open = Binding(get: { editing == row.id }, set: { editing = $0 ? row.id : nil })
    Button { editing = row.id } label: {
      HStack(spacing: NX.Space.m) {
        HStack(spacing: NX.Space.s) {
          HStack(spacing: 3) { ForEach(sources, id: \.self) { SourceSwatch(source: $0) } }.frame(width: CGFloat(marks) * 11 - 3, alignment: .leading)
          Text(row.model).font(NX.Font.mono).lineLimit(1).truncationMode(.middle)
          if let seller = row.seller { Text(seller.rawValue).font(NX.Font.caption).foregroundStyle(NX.textTertiary).lineLimit(1) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        price(row.price?.input)
        price(row.price?.cached)
        price(row.price?.output)
        origin.frame(width: Self.origin, alignment: .leading)
          .popover(isPresented: open, arrowEdge: .bottom) {
            PriceEditor(row: row) { save($0); editing = nil }.panelSurface()
          }
          .padding(.leading, NX.Space.l)
      }
      .font(NX.Font.callout).monospacedDigit()
      .frame(height: 36).padding(.horizontal, 8).contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .hoverHighlight(radius: NX.Radius.small, selected: editing == row.id)
    .padding(.horizontal, -8)
    .help(listed(sources.map(\.rawValue)) + "\n" + L("Click for its history, or to set your own price"))
  }

  private func price(_ value: Decimal?) -> some View {
    Text(value.map(Self.format) ?? "—")
      .foregroundStyle(value == nil ? NX.textTertiary : NX.textPrimary)
      .frame(width: Self.column, alignment: .trailing)
  }

  static func format(_ v: Decimal) -> String { "$" + v.formatted(.number.precision(.fractionLength(2...4))) }

  @ViewBuilder private var origin: some View {
    if let p = row.price {
      switch p.origin {
      case .official:
        Text(p.next.map { L("New price on %@", NXFormat.statedDay($0.day)) } ?? L("Official page"))
          .foregroundStyle(NX.textSecondary).help(L("Checked %@", p.checked))
      case .online: Text(L("Public price list")).foregroundStyle(NX.textSecondary).help(L("Checked %@", p.checked))
      case .imported: Text(L("Imported")).foregroundStyle(NX.textSecondary)
      case .custom: Label(L("Set by you"), systemImage: "pencil").foregroundStyle(NX.textSecondary)
      case .estimated: Text(L("Estimated from %@", p.basis ?? "")).foregroundStyle(NX.warning).lineLimit(1).truncationMode(.middle).help(p.basis ?? "")
      }
    } else {
      Text(L("No price yet")).foregroundStyle(NX.warning)
    }
  }
}

/// What is known about a price, and the user's own. Three figures are enough for that: cache writes
/// follow from the input price.
private struct PriceEditor: View {
  let row: UsageModelPrice
  var done: (CustomPrice?) -> Void
  @State private var input: String
  @State private var cached: String
  @State private var output: String

  init(row: UsageModelPrice, done: @escaping (CustomPrice?) -> Void) {
    self.row = row
    self.done = done
    func text(_ v: Decimal?) -> String { v.map { "\($0)" } ?? "" }
    _input = State(initialValue: text(row.price?.input))
    _cached = State(initialValue: text(row.price?.cached))
    _output = State(initialValue: text(row.price?.output))
  }

  private var price: CustomPrice? {
    func number(_ s: String) -> Decimal? {
      Decimal(string: s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."), locale: Locale(identifier: "en_US_POSIX"))
        .flatMap { $0 >= 0 && $0 < 100_000 ? $0 : nil }
    }
    guard let i = number(input), let o = number(output) else { return nil }
    guard let c = cached.isEmpty ? i : number(cached) else { return nil }
    return CustomPrice(source: row.source, model: row.model, input: i, output: o, cached: c)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: NX.Space.m) {
      VStack(alignment: .leading, spacing: 2) {
        Text(row.model).font(NX.Font.cardTitle).lineLimit(1)
        Text(L("USD per million tokens")).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
      }
      if let facts, !facts.isEmpty {
        VStack(alignment: .leading, spacing: 3) { ForEach(facts, id: \.self) { Text($0).fixedSize(horizontal: false, vertical: true) } }
          .font(NX.Font.caption).foregroundStyle(NX.textSecondary).monospacedDigit()
      }
      Grid(alignment: .leading, horizontalSpacing: NX.Space.m, verticalSpacing: NX.Space.s) {
        field(L("Input"), $input)
        field(L("Cache read"), $cached)
        field(L("Output"), $output)
      }
      HStack {
        if row.price?.origin == .custom { Button(L("Use Known Price")) { done(nil) }.buttonStyle(.quiet) }
        Spacer(minLength: NX.Space.l)
        Button(L("Save")) { if let price { done(price) } }.keyboardShortcut(.defaultAction).disabled(price == nil)
      }
    }
    .padding(NX.Space.l)
    .frame(width: 290)
  }

  /// Where the price comes from, what it was and what it will be.
  private var facts: [String]? {
    guard let p = row.price, p.origin != .custom else { return nil }
    func rates(_ c: ModelPrice.Change) -> String { L("%@ in, %@ out", PriceRow.format(c.input), PriceRow.format(c.output)) }
    var lines = [String]()
    if p.origin == .official || p.origin == .online { lines.append(L("Checked %@", NXFormat.statedDay(p.checked))) }
    if let day = p.effective { lines.append(L("Applies since %@", NXFormat.statedDay(day))) }
    lines += p.changes.suffix(3).reversed().map { L("Until %@: %@", NXFormat.statedDay($0.day), rates($0)) }
    if let next = p.next { lines.append(L("From %@: %@", NXFormat.statedDay(next.day), rates(next))) }
    if let n = p.threshold { lines.append(L("Requests with more than %@ input tokens cost more.", NXFormat.integer(n))) }
    return lines
  }

  private func field(_ title: String, _ text: Binding<String>) -> some View {
    GridRow {
      Text(title).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
      TextField(title, text: text, prompt: Text("0.00")).labelsHidden().textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).monospacedDigit()
    }
  }
}

/// Shown on the overview while some model has no price of its own and nobody is looking one up.
struct MissingPriceNotice: View {
  let store: LocalUsageStore
  let prices: PriceUpdater
  var openPrices: () -> Void

  var body: some View {
    let missing = store.snapshot.modelsWithoutPrice
    if let first = missing.first, !prices.automatic {
      let title = missing.count > 1
        ? L("%@ models have no published price yet", missing.count)
        : first.price == nil ? L("No price known for %@", first.model) : L("%@ is priced by estimate", first.model)
      UsageOffer(
        symbol: "tag", title: title,
        message: L("Turn on price updates once, and new models are priced without updating the app."),
        accept: L("Update Prices Automatically"), action: { prices.setAutomatic(true) }
      ) {
        Button(L("Details"), action: openPrices).buttonStyle(.quiet)
      }
    }
  }
}

/// The cost of one call, with "≈" in front when it is an estimate.
func costText(_ value: String, estimated: Bool) -> String { estimated ? "≈ " + value : value }
