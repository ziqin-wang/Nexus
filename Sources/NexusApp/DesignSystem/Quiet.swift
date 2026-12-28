import SwiftUI
import NexusCore

// The parts every page is laid out with: one figure that leads, a few beside it, choices as plain words
// and tables without lines. All of them stay behind the numbers they show.

// MARK: - Figures

/// What a page answers first: one large figure, a line that explains it, and at most a few more figures
/// beside it, or below it where the window is narrow. Holds text only: `ViewThatFits` builds its content
/// anew at every measurement, which a system control does not survive.
struct Headline<Figures: View>: View {
    var label: String
    var value: String
    /// Short facts about the figure, each with more to say when pointed at.
    var notes: [(text: String, help: String)] = []
    @ViewBuilder var figures: Figures

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .lastTextBaseline, spacing: 40) { lead; Spacer(minLength: 0); figures }
            VStack(alignment: .leading, spacing: NX.Space.l) { lead; HStack(alignment: .lastTextBaseline, spacing: 32) { figures } }
        }
    }

    private var lead: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
            Text(value).font(NX.Font.hero).contentTransition(.numericText())
            if !notes.isEmpty {
                HStack(spacing: 6) {
                    ForEach(notes.indices, id: \.self) { i in
                        if i > 0 { Text("·").foregroundStyle(NX.textTertiary) }
                        Text(notes[i].text).help(notes[i].help)
                    }
                }
                .font(NX.Font.callout).foregroundStyle(NX.textSecondary).monospacedDigit()
            }
        }
        .lineLimit(1).fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// A figure with its bar: how busy, how full, how much is left.
struct Reading: View {
    var label: String
    var value: String
    /// Nil draws no bar, for figures that have no upper end.
    var fraction: Double?
    var color: Color = NX.data
    var detail: String?
    /// Only when something is wrong.
    var tone: Tone?
    /// Leaves the room of the bar free beside readings that have one.
    var keepsBarSpace = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(value).font(NX.Font.metricM).contentTransition(.numericText()).minimumScaleFactor(0.7)
                if let tone { Image(systemName: tone.symbol).font(.system(size: 11)).foregroundStyle(tone.color) }
            }
            if let fraction { MeterBar(fraction: fraction, color: color) } else if keepsBarSpace { Color.clear.frame(height: 4) }
            if let detail { Text(detail).font(NX.Font.caption).foregroundStyle(NX.textTertiary).minimumScaleFactor(0.85) }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// One thing that is measured: its name, the value now, a few words about it, and below them how it went.
/// What belongs to the chart, such as its key, stands opposite the name.
struct TrendBlock<Key: View, Content: View>: View {
    var title: String
    var value: String
    var note: String?
    @ViewBuilder var key: Key
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: NX.Space.m) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: NX.Space.m) {
                    Text(title).font(NX.Font.sectionTitle).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    key.fixedSize()
                }
                HStack(alignment: .firstTextBaseline, spacing: NX.Space.s) {
                    Text(value).font(NX.Font.metricL).contentTransition(.numericText()).minimumScaleFactor(0.7)
                    if let note { Text(note).font(NX.Font.callout).foregroundStyle(NX.textSecondary).monospacedDigit() }
                }
            }
            .lineLimit(1)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// How a series went, in small type: average, peak and low.
struct TrendStats: View {
    var stats: SeriesStatistics
    var style: ValueStyle

    var body: some View {
        HStack(spacing: NX.Space.m) {
            ForEach([(L("Average"), stats.average), (L("Peak"), stats.peak), (L("Low"), stats.minimum)], id: \.0) { name, value in
                HStack(spacing: 4) {
                    Text(name).foregroundStyle(NX.textTertiary)
                    Text(value.map(style.format) ?? "—").foregroundStyle(NX.textSecondary)
                }
            }
        }
        .font(NX.Font.caption).monospacedDigit().lineLimit(1)
    }
}

// MARK: - Choices

/// A few choices as words side by side. The chosen one stands on a faint ground, nothing else is drawn.
/// Its first word lines up with the text above and below it.
struct QuietTabs<Value: Hashable>: View {
    var title: String
    @Binding var selection: Value
    var options: [(value: Value, name: String)]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.value) { option in
                let chosen = option.value == selection
                Button { selection = option.value } label: {
                    // As wide as its heavier self, so that choosing it moves nothing.
                    Text(option.name).fontWeight(.medium).hidden()
                        .overlay { Text(option.name).fontWeight(chosen ? .medium : .regular).foregroundStyle(chosen ? NX.textPrimary : NX.textSecondary).fixedSize() }
                        .font(NX.Font.callout)
                        .padding(.horizontal, 9).frame(height: 24)
                        .background(chosen ? NX.track : .clear, in: RoundedRectangle(cornerRadius: NX.Radius.small, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverHighlight(radius: NX.Radius.small)
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
        .fixedSize()
        .padding(.horizontal, -9)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

/// The current choice as a word with an arrow, for lists that are too long to stand side by side.
struct QuietMenu<Value: Hashable>: View {
    var title: String
    @Binding var selection: Value
    var options: [(value: Value, name: String)]

    var body: some View {
        Menu {
            Picker(title, selection: $selection) { ForEach(options, id: \.value) { Text($0.name).tag($0.value) } }
                .pickerStyle(.inline).labelsHidden()
        } label: {
            Text(options.first { $0.value == selection }?.name ?? "—").font(NX.Font.callout)
        }
        .menuStyle(.borderlessButton).tint(NX.textSecondary).fixedSize().help(title)
        .accessibilityLabel(title)
    }
}

/// Finds something within a page.
struct QuietSearch: View {
    var prompt: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(NX.textTertiary)
            TextField(prompt, text: $text).textFieldStyle(.plain).font(NX.Font.callout)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(NX.textTertiary) }
                    .buttonStyle(.plain).accessibilityLabel(L("Clear"))
            }
        }
        .padding(.horizontal, 8).frame(width: 176, height: 26)
        .background(NX.track, in: RoundedRectangle(cornerRadius: NX.Radius.small, style: .continuous))
    }
}

// MARK: - Lists

/// Something that waits for a decision: what it is about, what is the matter, and what can be done.
struct AttentionRow<Actions: View>: View {
    var symbol: String
    var color: Color = NX.textSecondary
    var subject: String
    var sentence = ""
    var open: (() -> Void)?
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(color).frame(width: 28)
            if let open {
                Button(action: open) { words.contentShape(Rectangle()) }.buttonStyle(.plain)
            } else {
                words
            }
            actions
        }
        .frame(minHeight: 34)
        .padding(.horizontal, 8)
        .hoverHighlight(radius: NX.Radius.small)
        .padding(.horizontal, -8)
    }

    private var words: some View {
        (Text(subject).fontWeight(.medium) + Text("  " + sentence).foregroundStyle(NX.textSecondary))
            .font(NX.Font.body).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Something to read only when asked for: one line until it is clicked.
struct Fold<Content: View>: View {
    var title: String
    @ViewBuilder var content: Content
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: NX.Space.m) {
            Button { withAnimation(.smooth(duration: 0.2)) { open.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).rotationEffect(.degrees(open ? 90 : 0))
                    Text(title)
                }
            }
            .buttonStyle(.quiet).padding(.horizontal, -7)
            .accessibilityValue(open ? L("Expanded") : L("Collapsed"))
            if open { content }
        }
    }
}

/// Text to be read or copied exactly as it stands.
struct CodeBlock: View {
    var text: String

    var body: some View {
        Text(text).font(NX.Font.mono).textSelection(.enabled)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(NX.surface, in: RoundedRectangle(cornerRadius: NX.Radius.medium, style: .continuous))
    }
}

/// A column of a `QuietTable`.
struct QuietColumn<Row>: Identifiable {
    /// Names are sorted from A, figures from the largest.
    enum Order {
        case name((Row) -> String), figure((Row) -> Double)
    }

    let title: String
    /// Nil for the one column that takes the room the others leave.
    let width: CGFloat?
    let trailing: Bool
    /// Nil for a column that cannot be sorted by.
    let order: Order?
    let help: (Row) -> String
    let text: (Row) -> Text
    var id: String { title }

    static func name(_ title: String, width: CGFloat? = nil, order: ((Row) -> String)? = nil, help: @escaping (Row) -> String = { _ in "" }, text: @escaping (Row) -> Text) -> Self {
        Self(title: title, width: width, trailing: false, order: order.map(Order.name), help: help, text: text)
    }

    static func figure(_ title: String, width: CGFloat = 72, order: ((Row) -> Double)? = nil, help: @escaping (Row) -> String = { _ in "" }, text: @escaping (Row) -> Text) -> Self {
        Self(title: title, width: width, trailing: true, order: order.map(Order.figure), help: help, text: text)
    }
}

/// A table without lines: quiet headings that sort when clicked, rows that light up under the pointer.
/// Rows come in the order they are given until a heading is clicked. With `detail`, a click on a row
/// opens it.
struct QuietTable<Row: Identifiable, Detail: View>: View {
    private let rows: [Row]
    private let columns: [QuietColumn<Row>]
    /// The heading that names the order the rows already have.
    private let given: String?
    private let lit: (Row) -> Bool
    private let point: ((Row?) -> Void)?
    private let detail: (Row) -> Detail
    @State private var sort: (column: String, turned: Bool)?
    @State private var open: Row.ID?

    /// - Parameters:
    ///   - lit: Rows to light up although the pointer is elsewhere, for instance on their part of a ring.
    ///   - point: Told which row the pointer is on.
    init(_ rows: [Row], columns: [QuietColumn<Row>], sortedBy given: String? = nil, lit: @escaping (Row) -> Bool = { _ in false }, point: ((Row?) -> Void)? = nil,
         @ViewBuilder detail: @escaping (Row) -> Detail) {
        self.rows = rows
        self.columns = columns
        self.given = given
        self.lit = lit
        self.point = point
        self.detail = detail
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            header
            ForEach(sorted) { row($0) }
        }
        .font(NX.Font.callout).monospacedDigit().lineLimit(1)
    }

    private var sorted: [Row] {
        guard let sort, let order = columns.first(where: { $0.title == sort.column })?.order else { return rows }
        let sorted: [Row] = switch order {
        case .name(let key): rows.sorted { key($0).localizedStandardCompare(key($1)) == .orderedAscending }
        case .figure(let key): rows.sorted { key($0) > key($1) }
        }
        return sort.turned ? sorted.reversed() : sorted
    }

    private var header: some View {
        HStack(spacing: NX.Space.m) {
            ForEach(columns) { c in
                let active = (sort?.column ?? given) == c.title
                Group {
                    if c.order != nil {
                        Button { choose(c.title) } label: {
                            HStack(spacing: 3) {
                                if active && c.trailing { arrow }
                                Text(c.title).foregroundStyle(active ? NX.textSecondary : NX.textTertiary)
                                if active && !c.trailing { arrow }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(L("Sort by %@", c.title))
                    } else {
                        Text(c.title).foregroundStyle(NX.textTertiary)
                    }
                }
                .modifier(ColumnFrame(width: c.width, trailing: c.trailing))
            }
        }
        .font(NX.Font.caption)
        .frame(height: 26)
    }

    private var arrow: some View {
        Image(systemName: sort?.turned == true ? "chevron.up" : "chevron.down").font(.system(size: 7, weight: .semibold)).foregroundStyle(NX.textTertiary)
    }

    private func choose(_ title: String) {
        let now = sort?.column ?? given
        sort = now == title ? (title, !(sort?.turned ?? false)) : (title, false)
    }

    @ViewBuilder private func row(_ row: Row) -> some View {
        let cells = HStack(spacing: NX.Space.m) {
            ForEach(columns) { c in
                let help = c.help(row)
                c.text(row).truncationMode(.middle).modifier(ColumnFrame(width: c.width, trailing: c.trailing)).help(help)
            }
        }
        .frame(height: 34)
        .padding(.horizontal, 8)
        .contentShape(Rectangle())
        Group {
            if Detail.self == EmptyView.self {
                cells
            } else {
                Button { open = row.id } label: { cells }.buttonStyle(.plain)
                    .popover(isPresented: Binding(get: { open == row.id }, set: { if !$0 { open = nil } }), arrowEdge: .bottom) { detail(row).panelSurface() }
            }
        }
        .background(lit(row) ? NX.hover : .clear, in: RoundedRectangle(cornerRadius: NX.Radius.small, style: .continuous))
        .hoverHighlight(radius: NX.Radius.small, selected: open == row.id)
        .onHover { point?($0 ? row : nil) }
        .padding(.horizontal, -8)
        .accessibilityElement(children: .combine)
    }
}

extension QuietTable where Detail == EmptyView {
    init(_ rows: [Row], columns: [QuietColumn<Row>], sortedBy given: String? = nil, lit: @escaping (Row) -> Bool = { _ in false }, point: ((Row?) -> Void)? = nil) {
        self.init(rows, columns: columns, sortedBy: given, lit: lit, point: point) { _ in EmptyView() }
    }
}

private struct ColumnFrame: ViewModifier {
    var width: CGFloat?
    var trailing: Bool

    func body(content: Content) -> some View {
        if let width {
            content.frame(width: width, alignment: trailing ? .trailing : .leading)
        } else {
            content.frame(maxWidth: .infinity, alignment: trailing ? .trailing : .leading)
        }
    }
}
