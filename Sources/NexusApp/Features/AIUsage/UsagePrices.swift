import NexusCore
import SwiftUI

/// Prices tab: what each model costs, where that figure comes from, and how it stays current.
struct UsagePrices: View {
  let store: LocalUsageStore
  @State private var editing: String?

  var body: some View {
    let data = store.snapshot
    VStack(alignment: .leading, spacing: 28) {
      updates(data)
      VStack(alignment: .leading, spacing: 0) {
        SectionTitle(title: L("Models You Use"), detail: L("USD per million tokens"))
        if data.prices.isEmpty {
          Text(L("Models appear here once usage has been recorded.")).font(NX.Font.callout).foregroundStyle(NX.textSecondary).padding(.top, 6)
        } else {
          header
          ForEach(data.prices) { row in
            PriceRow(row: row, editing: $editing) { store.setPrice($0, source: row.source, model: row.model) }
          }
        }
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
          Text(L("Downloads a public price list once a day, and right away when a new model appears. Nothing about you or your usage is sent."))
            .font(NX.Font.callout).foregroundStyle(NX.textSecondary).fixedSize(horizontal: false, vertical: true)
          HStack(spacing: 6) {
            if store.updatingPrices {
              ProgressView().controlSize(.mini)
              Text(L("Updating prices…"))
            } else if let error = store.priceError {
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
        if store.updatesPrices {
          Button(L("Update Now")) { store.updatePrices() }.disabled(store.updatingPrices)
        }
        Toggle(L("Keep prices up to date"), isOn: Binding(get: { store.updatesPrices }, set: { store.setUpdatesPrices($0) }))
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
    HStack(alignment: .firstTextBaseline, spacing: NX.Space.m) {
      Text(L("A model without a price of its own is estimated from the closest version of the same line. Price changes apply to past usage as well."))
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
      if data.hasImportedPrices { Button(L("Remove Imported Prices")) { store.removeImportedPrices() }.buttonStyle(.quiet) }
      Button(L("Import prices…")) {
        if let url = FilePanels.chooseFile(title: L("Choose local pricing file"), allowedExtensions: ["json"]) { store.refresh(priceFile: url) }
      }
      .buttonStyle(.quiet).disabled(!store.enabled || store.busy)
    }
    .font(NX.Font.caption).foregroundStyle(NX.textTertiary)
  }
}

private struct PriceRow: View {
  static let column: CGFloat = 76, origin: CGFloat = 176
  let row: UsageModelPrice
  @Binding var editing: String?
  var save: (CustomPrice?) -> Void

  var body: some View {
    let open = Binding(get: { editing == row.id }, set: { editing = $0 ? row.id : nil })
    Button { editing = row.id } label: {
      HStack(spacing: NX.Space.m) {
        HStack(spacing: NX.Space.s) {
          SourceSwatch(source: row.source)
          Text(row.model).font(NX.Font.mono).lineLimit(1).truncationMode(.middle)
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
    .help(L("Click to set your own price"))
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
      case .official: Text(L("Official page")).foregroundStyle(NX.textSecondary).help(L("Checked %@", p.checked))
      case .online: Text(L("Public price list")).foregroundStyle(NX.textSecondary).help(L("Checked %@", p.checked))
      case .imported: Text(L("Imported")).foregroundStyle(NX.textSecondary)
      case .custom: Label(L("Set by you"), systemImage: "pencil").foregroundStyle(NX.textSecondary)
      case .estimated: Text(L("Estimated from %@", p.basis ?? "")).foregroundStyle(NX.warning).lineLimit(1).truncationMode(.middle)
      }
    } else {
      Text(L("No price yet")).foregroundStyle(NX.warning)
    }
  }
}

/// Three figures are enough; cache writes follow from the input price.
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
    .frame(width: 260)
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
  var openPrices: () -> Void

  var body: some View {
    let missing = store.snapshot.modelsWithoutPrice
    if let first = missing.first, !store.updatesPrices {
      let name = missing.count > 1 ? LP("%@ model", "%@ models", missing.count) : first.model
      let unpriced = missing.contains { $0.price == nil }
      HStack(alignment: .center, spacing: NX.Space.m) {
        Image(systemName: "tag").font(.system(size: 13)).foregroundStyle(NX.accent)
        VStack(alignment: .leading, spacing: 2) {
          Text(unpriced ? L("No price known for %@", name) : L("%@ is priced by estimate", name)).font(NX.Font.bodyMedium)
          Text(L("Turn on price updates once, and new models are priced without updating the app.")).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
        }
        Spacer(minLength: 0)
        Button(L("Details"), action: openPrices).buttonStyle(.quiet)
        Button(L("Update Prices Automatically")) { store.setUpdatesPrices(true) }.buttonStyle(.borderedProminent)
      }
      .padding(.horizontal, NX.Space.l).padding(.vertical, NX.Space.m)
      .background(NX.selection, in: RoundedRectangle(cornerRadius: NX.Radius.card, style: .continuous))
    }
  }
}

/// A cost with "≈" in front when part of it is estimated.
func costText(_ value: String, estimated: Bool) -> String { estimated ? "≈ " + value : value }
