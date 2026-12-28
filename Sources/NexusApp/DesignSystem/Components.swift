import SwiftUI
import NexusCore

// MARK: - Containers

/// A panel that holds related content together. Quiet by design: no border, no shadow.
struct Card<Content: View>: View {
    var padding: CGFloat = NX.Space.l
    var fill: Color = NX.surface
    var fillHeight = false
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, maxHeight: fillHeight ? .infinity : nil, alignment: .topLeading)
            .background(fill, in: RoundedRectangle(cornerRadius: NX.Radius.card, style: .continuous))
    }
}

/// Cards side by side while each keeps at least `minimum` points, otherwise wrapped into fewer
/// columns. Cards of one row share its height; a last, shorter row is stretched to the full width
/// unless `fillsLastRow` is off.
struct CardColumns: Layout {
    var minimum: CGFloat
    var spacing: CGFloat = NX.Space.l
    var lineSpacing: CGFloat?
    var fillsLastRow = true

    private func rows(_ width: CGFloat, _ views: Subviews) -> [(size: CGSize, items: Range<Int>)] {
        guard !views.isEmpty, width.isFinite else { return [] }
        var fit = max(1, min(views.count, Int((width + spacing) / (minimum + spacing))))
        // Seven in a grid stand as four and three, not as five and two.
        if !fillsLastRow { fit = views.count.dividedUp(by: views.count.dividedUp(by: fit)) }
        return stride(from: 0, to: views.count, by: fit).map { start in
            let items = start..<min(start + fit, views.count)
            let columns = CGFloat(fillsLastRow ? items.count : fit)
            let column = max(0, (width - spacing * (columns - 1)) / columns)
            let height = items.map { views[$0].sizeThatFits(ProposedViewSize(width: column, height: nil)).height }.max() ?? 0
            return (CGSize(width: column, height: height), items)
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        // An open-ended proposal asks for the ideal size: every card beside the others.
        let ideal = minimum * CGFloat(subviews.count) + spacing * CGFloat(max(0, subviews.count - 1))
        let width = proposal.width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? ideal
        let rows = rows(width, subviews)
        return CGSize(width: width, height: rows.map(\.size.height).reduce(0, +) + (lineSpacing ?? spacing) * CGFloat(max(0, rows.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(bounds.width, subviews) {
            for (i, item) in row.items.enumerated() {
                subviews[item].place(at: CGPoint(x: bounds.minX + CGFloat(i) * (row.size.width + spacing), y: y), proposal: ProposedViewSize(row.size))
            }
            y += row.size.height + (lineSpacing ?? spacing)
        }
    }
}

private extension Int {
    func dividedUp(by other: Int) -> Int { (self + other - 1) / other }
}

/// Title of a panel. The symbol is kept for callers but not drawn: the words say it already.
struct CardHeader<Accessory: View>: View {
    var title: String
    var subtitle: String?
    @ViewBuilder var accessory: Accessory

    init(_ title: String, symbol: String? = nil, subtitle: String? = nil, @ViewBuilder accessory: () -> Accessory = { EmptyView() }) {
        self.title = title
        self.subtitle = subtitle
        self.accessory = accessory()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: NX.Space.s) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(NX.Font.cardTitle)
                if let subtitle {
                    Text(subtitle).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
                }
            }
            Spacer(minLength: NX.Space.s)
            accessory
        }
    }
}

/// Standard scrolling page body with consistent insets and canvas background.
struct Page<Content: View>: View {
    var maxWidth: CGFloat? = nil
    var spacing: CGFloat = NX.Space.l
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: spacing) {
                content
            }
            .frame(maxWidth: maxWidth ?? .infinity, alignment: .leading)
            .padding(.horizontal, NX.Space.xl)
            .padding(.vertical, NX.Space.l + 4)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .scrollContentBackground(.hidden)
        .background(NX.canvas)
    }
}

/// Heads a group of content that lies directly on the page.
struct SectionTitle<Accessory: View>: View {
    var title: String
    var detail: String?
    @ViewBuilder var accessory: Accessory

    init(title: String, detail: String? = nil, @ViewBuilder accessory: () -> Accessory = { EmptyView() }) {
        self.title = title
        self.detail = detail
        self.accessory = accessory()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: NX.Space.s) {
            Text(title).font(NX.Font.sectionTitle).accessibilityAddTraits(.isHeader)
            if let detail { Text(detail).font(NX.Font.callout).foregroundStyle(NX.textTertiary).monospacedDigit() }
            Spacer(minLength: NX.Space.s)
            accessory
        }
        .padding(.top, NX.Space.xs)
    }
}

extension View {
    /// Reports the width on offer, never the content's own. Content that is too wide for a moment
    /// would otherwise keep the layout that made it too wide.
    func offeredWidth(_ width: Binding<CGFloat>) -> some View {
        frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width.wrappedValue = $0 }
    }
}

/// Main content with an inspector beside it. When the window is too narrow for both, the
/// inspector takes the place of the content and offers the way back.
struct InspectorLayout<Main: View, Detail: View>: View {
    var isPresented: Bool
    var detailWidth: CGFloat = 340
    var breakpoint: CGFloat = 860
    var back: () -> Void
    @ViewBuilder var main: Main
    @ViewBuilder var detail: Detail

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width >= breakpoint
            HStack(spacing: 0) {
                if wide || !isPresented {
                    main.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if isPresented {
                    if wide { Rectangle().fill(NX.hairline).frame(width: 1).ignoresSafeArea() }
                    VStack(spacing: 0) {
                        if !wide {
                            Button(action: back) { Label(L("Back"), systemImage: "chevron.left") }
                                .buttonStyle(.quiet)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, NX.Space.m)
                                .padding(.top, NX.Space.s)
                        }
                        detail.environment(\.inspectorFillsPage, !wide)
                    }
                    .frame(width: wide ? min(detailWidth, geo.size.width * 0.42) : nil)
                    .frame(maxWidth: wide ? nil : .infinity, maxHeight: .infinity)
                    .background(NX.canvas)
                }
            }
        }
        .background(NX.canvas)
    }
}

private struct InspectorFillsPageKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// The inspector covers the page and has a Back button, so it needs no close button of its own.
    var inspectorFillsPage: Bool {
        get { self[InspectorFillsPageKey.self] }
        set { self[InspectorFillsPageKey.self] = newValue }
    }
}

/// Closes an inspector that stands beside its list; Escape works either way.
struct InspectorCloseButton: View {
    @Environment(\.inspectorFillsPage) private var fillsPage
    var close: () -> Void

    var body: some View {
        Button(action: close) { Image(systemName: "xmark").font(.system(size: 11, weight: .medium)) }
            .buttonStyle(.quiet).keyboardShortcut(.cancelAction).accessibilityLabel(L("Close"))
            .frame(width: fillsPage ? 0 : nil).opacity(fillsPage ? 0 : 1).accessibilityHidden(fillsPage)
    }
}

// MARK: - Status

struct StatusDot: View {
    var tone: Tone
    var size: CGFloat = 8

    var body: some View {
        Circle()
            .fill(tone.color)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// A state in words, with its symbol carrying the colour.
struct StatusPill: View {
    var tone: Tone
    var text: String
    var symbol: String? = nil
    var compact = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol ?? tone.symbol)
                .font(.system(size: compact ? 9 : 10.5, weight: .semibold))
                .foregroundStyle(tone.color)
            Text(text)
                .font(compact ? NX.Font.caption : NX.Font.callout)
                .foregroundStyle(NX.textSecondary)
                .lineLimit(1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(text)")
    }
}

struct SimulatedBadge: View {
    var body: some View {
        Text(L("Simulated"))
            .font(NX.Font.captionMedium)
            .foregroundStyle(NX.simulated)
            .help(L("Fictional data produced by Simulation mode. No real system was contacted."))
            .accessibilityLabel(L("Simulated data"))
    }
}

/// Where a figure comes from, in words; the explanation is one hover away.
struct ProvenanceBadge: View {
    var provenance: DataProvenance

    var body: some View {
        TagChip(text: provenance.title)
            .help(provenance.explanation)
            .accessibilityLabel(L("Source: %@", provenance.title))
    }
}

struct TagChip: View {
    var text: String

    var body: some View {
        Text(text)
            .font(NX.Font.caption)
            .foregroundStyle(NX.textSecondary)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(NX.track, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

/// Explicitly marks a value as unavailable instead of inventing one.
struct UnavailableValue: View {
    var reason: UnavailableReason
    var compact = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: reason == .awaitingSample ? "hourglass" : "circle.slash")
                .font(.system(size: 10, weight: .semibold))
            Text(reason.title).font(compact ? NX.Font.caption : NX.Font.callout)
        }
        .foregroundStyle(NX.textTertiary)
        .help(reason.explanation)
        .accessibilityLabel("\(reason.title). \(reason.explanation)")
    }
}

// MARK: - Meters

struct MeterBar: View {
    var fraction: Double?
    var color: Color = NX.data
    var height: CGFloat = 4

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(fraction == nil ? NX.track : color.opacity(0.16))
                if let f = fraction, f.isFinite {
                    Capsule().fill(color)
                        .frame(width: max(height, geo.size.width * min(1, max(0, f))))
                }
            }
        }
        .frame(height: height)
        .animation(.smooth(duration: 0.35), value: fraction)
        .accessibilityElement()
        .accessibilityValue(fraction.map { NXFormat.percent($0) } ?? L("unavailable"))
    }
}

/// Segmented horizontal bar (e.g. memory composition), with 2px gaps between segments.
struct SegmentBar: View {
    struct Segment: Identifiable {
        var id: String
        var value: Double
        var color: Color
    }

    var segments: [Segment]
    var total: Double
    var height: CGFloat = 8

    var body: some View {
        GeometryReader { geo in
            let usable = max(0, geo.size.width - CGFloat(max(0, segments.count - 1)) * 2)
            HStack(spacing: 2) {
                ForEach(segments) { s in
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(s.color)
                        .frame(width: total > 0 ? max(0, usable * CGFloat(s.value / total)) : 0)
                }
                Spacer(minLength: 0)
            }
            .background(NX.track, in: RoundedRectangle(cornerRadius: 2, style: .continuous))
        }
        .frame(height: height)
        .animation(.smooth(duration: 0.35), value: segments.map(\.value))
    }
}

struct RingGauge<Center: View>: View {
    var fraction: Double?
    var color: Color = NX.data
    var lineWidth: CGFloat = 5
    @ViewBuilder var center: Center

    var body: some View {
        ZStack {
            Circle().stroke(fraction == nil ? NX.track : color.opacity(0.16), lineWidth: lineWidth)
            if let f = fraction, f.isFinite {
                Circle()
                    .trim(from: 0, to: min(1, max(0.002, f)))
                    .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            center
        }
        .animation(.smooth(duration: 0.45), value: fraction)
    }
}

// MARK: - Values

struct MetricBlock: View {
    var label: String
    var value: String
    var unit: String? = nil
    var detail: String? = nil
    var font: Font = NX.Font.metricM

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(NX.Font.caption).foregroundStyle(NX.textSecondary).lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(font).contentTransition(.numericText()).lineLimit(1).minimumScaleFactor(0.6)
                if let unit { Text(unit).font(NX.Font.callout).foregroundStyle(NX.textSecondary) }
            }
            if let detail {
                Text(detail).font(NX.Font.caption).foregroundStyle(NX.textTertiary).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct KeyValueRow<Value: View>: View {
    var key: String
    @ViewBuilder var value: Value

    init(_ key: String, @ViewBuilder value: () -> Value) {
        self.key = key
        self.value = value()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(key).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
            Spacer(minLength: NX.Space.m)
            value.font(NX.Font.callout).multilineTextAlignment(.trailing)
        }
        .padding(.vertical, 3)
    }
}

extension KeyValueRow where Value == Text {
    init(_ key: String, _ value: String) {
        self.key = key
        self.value = Text(value)
    }
}

struct IconTile: View {
    var symbol: String
    var color: Color
    var size: CGFloat = 28

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.46, weight: .medium))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// The first character of a name on a tinted tile: tells services apart without logos.
struct Monogram: View {
    var name: String
    var color: Color
    var size: CGFloat = 28

    var body: some View {
        Text(String(name.first { !$0.isWhitespace } ?? "·").uppercased())
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            .accessibilityHidden(true)
    }
}

// MARK: - States

struct EmptyStateView<Actions: View>: View {
    var symbol: String
    var title: String
    var message: String
    @ViewBuilder var actions: Actions

    init(symbol: String, title: String, message: String, @ViewBuilder actions: () -> Actions = { EmptyView() }) {
        self.symbol = symbol
        self.title = title
        self.message = message
        self.actions = actions()
    }

    var body: some View {
        VStack(spacing: NX.Space.m) {
            Image(systemName: symbol)
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(NX.textTertiary)
                .accessibilityHidden(true)
            VStack(spacing: 4) {
                Text(title).font(NX.Font.cardTitle)
                Text(message).font(NX.Font.callout).foregroundStyle(NX.textSecondary).multilineTextAlignment(.center).frame(maxWidth: 360)
                    .fixedSize(horizontal: false, vertical: true)
            }
            actions
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, NX.Space.xl)
    }
}

/// Inline banner for notices, errors and permission states.
struct Notice: View {
    var tone: Tone
    var title: String
    var message: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: NX.Space.s) {
            Image(systemName: tone.symbol).foregroundStyle(tone.color).font(.system(size: 12, weight: .semibold))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(NX.Font.bodyMedium)
                if let message { Text(message).font(NX.Font.callout).foregroundStyle(NX.textSecondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 0)
            if let actionTitle, let action {
                Button(actionTitle, action: action).controlSize(.small)
            }
        }
        .padding(NX.Space.m)
        .background(tone.color.opacity(0.07), in: RoundedRectangle(cornerRadius: NX.Radius.medium, style: .continuous))
    }
}

extension View {
    /// Tells the user when saved data could not be read, and where the file still is.
    @ViewBuilder func unreadableNotice(_ copy: URL?) -> some View {
        if let copy {
            safeAreaInset(edge: .top, spacing: 0) {
                Notice(tone: .warning, title: L("The saved data could not be read"),
                       message: L("Nothing was deleted. The file was kept as %@, and this list starts empty.", copy.lastPathComponent),
                       actionTitle: L("Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([copy]) }
                    .padding(.horizontal, NX.Space.xl).padding(.vertical, NX.Space.s)
                    .background(NX.canvas)
            }
        } else {
            self
        }
    }
}

struct LoadingRow: View {
    var text: String

    var body: some View {
        HStack(spacing: NX.Space.s) {
            ProgressView().controlSize(.small)
            Text(text).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.vertical, NX.Space.l)
    }
}

// MARK: - Controls

struct RangePicker: View {
    @Binding var range: TimeRange
    var options: [TimeRange] = TimeRange.allCases

    var body: some View {
        Picker(L("Range"), selection: $range) {
            ForEach(options) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .help(L("Time range"))
    }
}

/// Text-like button that shows its shape on hover: for actions inside content.
struct QuietButtonStyle: ButtonStyle {
    var tint: Color = NX.textSecondary

    func makeBody(configuration: Configuration) -> some View { QuietButtonBody(configuration: configuration, tint: tint) }
}

private struct QuietButtonBody: View {
    var configuration: ButtonStyleConfiguration
    var tint: Color
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        configuration.label
            .font(NX.Font.callout)
            .foregroundStyle(hovering && tint == NX.textSecondary ? NX.textPrimary : tint)
            .padding(.horizontal, 7)
            .frame(minHeight: 24)
            .background(configuration.isPressed ? NX.track : hovering ? NX.hover : .clear, in: RoundedRectangle(cornerRadius: NX.Radius.small, style: .continuous))
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.4)
            .onHover { hovering = $0 && enabled }
    }
}

extension ButtonStyle where Self == QuietButtonStyle {
    static var quiet: QuietButtonStyle { QuietButtonStyle() }
    static func quiet(_ tint: Color) -> QuietButtonStyle { QuietButtonStyle(tint: tint) }
}

/// Round checkbox for things to do.
struct CheckCircle: View {
    var isOn: Bool
    var label: String
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: isOn ? "checkmark.circle.fill" : hovering ? "checkmark.circle" : "circle")
                .font(.system(size: 15, weight: .regular))
                .foregroundStyle(isOn ? NX.accent : hovering ? NX.accent : NX.textTertiary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? L("Done") : L("Not done"))
    }
}

extension View {
    /// Popovers and sheets open in windows of their own: they need the app's language for dates,
    /// and an opaque surface so their text never depends on what lies behind the window.
    func panelSurface() -> some View {
        environment(\.locale, NXLocalization.shared.locale).presentationBackground(NX.raised).tint(NX.accent)
    }
}

/// Text that is edited where it stands. It is plain text until it is clicked, so opening a page
/// never drops the caret into a title. It saves when it loses focus or on Return, and falls back
/// to the last good value when `commit` refuses.
struct InlineText: View {
    var placeholder: String
    var value: String
    var font: Font = NX.Font.body
    var multiline = false
    var commit: (String) -> Bool

    @State private var draft = ""
    @State private var editing = false
    @State private var hovering = false
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if editing { field } else { label }
        }
        .font(font)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(editing ? NX.track : hovering ? NX.hover : .clear, in: RoundedRectangle(cornerRadius: NX.Radius.small, style: .continuous))
        .contentShape(Rectangle())
        .padding(.horizontal, -6)
        .onHover { hovering = $0 }
        .accessibilityLabel(placeholder)
        .accessibilityValue(value)
    }

    private var label: some View {
        Button { draft = value; editing = true } label: {
            Text(value.isEmpty ? placeholder : value)
                .foregroundStyle(value.isEmpty ? AnyShapeStyle(NX.textTertiary) : AnyShapeStyle(.foreground))
                .lineLimit(multiline ? 20 : 1)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: multiline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var field: some View {
        TextField(placeholder, text: $draft, axis: multiline ? .vertical : .horizontal)
            .textFieldStyle(.plain)
            .focused($focused)
            .lineLimit(multiline ? 1...20 : 1...1)
            .takesFocus($focused, caretAtEnd: multiline)
            .onChange(of: focused) { _, now in if !now { finish() } }
            .onSubmit { finish() }
            .onExitCommand { draft = value; editing = false }
            .onDisappear { if editing { save() } }
    }

    private func finish() {
        guard editing else { return }
        save()
        editing = false
    }

    private func save() {
        guard draft != value else { return }
        if !commit(draft) { draft = value }
    }
}

extension View {
    /// Moves the caret here once the view is on screen. Setting focus while a view is still being
    /// inserted is ignored, so it waits for the next turn of the run loop.
    func takesFocus(_ focused: FocusState<Bool>.Binding, caretAtEnd: Bool = false) -> some View {
        onAppear {
            DispatchQueue.main.async {
                focused.wrappedValue = true
                guard caretAtEnd else { return }
                // Long text gets a caret at its end; short values stay selected, ready to be replaced.
                DispatchQueue.main.async {
                    guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView else { return }
                    editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
                }
            }
        }
    }
}

/// One line of an inspector: what it is on the left, its editable value on the right.
struct PropertyRow<Content: View>: View {
    var label: String
    @ViewBuilder var content: Content

    init(_ label: String, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: NX.Space.m) {
            Text(label).font(NX.Font.callout).foregroundStyle(NX.textSecondary)
                .frame(width: 76, alignment: .leading)
            content
                .font(NX.Font.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 26)
    }
}

/// Hover highlight for list-like rows.
struct HoverHighlight: ViewModifier {
    @State private var hovering = false
    var radius: CGFloat = NX.Radius.medium
    var selected = false

    func body(content: Content) -> some View {
        content
            .background(selected ? NX.selection : hovering ? NX.hover : .clear, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .onHover { hovering = $0 }
    }
}

extension View {
    /// A menu showing the current value: reads like text, not like a link.
    func valueMenu() -> some View { menuStyle(.borderlessButton).tint(NX.textPrimary).fixedSize().padding(.leading, -3) }

    func hoverHighlight(radius: CGFloat = NX.Radius.medium, selected: Bool = false) -> some View { modifier(HoverHighlight(radius: radius, selected: selected)) }

    /// Card-like click target with hover and pointer feedback.
    func clickable(_ action: @escaping () -> Void) -> some View {
        contentShape(Rectangle()).onTapGesture(perform: action)
    }
}

struct LegendSwatch: View {
    var color: Color
    var label: String
    var value: String? = nil

    var body: some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 10, height: 3)
            Text(label).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
            if let value { Text(value).font(NX.Font.captionMedium).monospacedDigit() }
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}
