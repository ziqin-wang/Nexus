import SwiftUI
import NexusCore

// MARK: - Containers

struct Card<Content: View>: View {
    var padding: CGFloat = NX.Space.l
    var fill: Color = NX.surface
    var fillHeight = false
    @ViewBuilder var content: Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, maxHeight: fillHeight ? .infinity : nil, alignment: .topLeading)
            .background(fill, in: RoundedRectangle(cornerRadius: NX.Radius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: NX.Radius.card, style: .continuous).strokeBorder(NX.hairline, lineWidth: 1))
            .shadow(color: .black.opacity(scheme == .light ? 0.035 : 0), radius: 1.5, x: 0, y: 1)
    }
}

struct CardHeader<Accessory: View>: View {
    var title: String
    var symbol: String?
    var subtitle: String?
    @ViewBuilder var accessory: Accessory

    init(_ title: String, symbol: String? = nil, subtitle: String? = nil, @ViewBuilder accessory: () -> Accessory = { EmptyView() }) {
        self.title = title
        self.symbol = symbol
        self.subtitle = subtitle
        self.accessory = accessory()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: NX.Space.s) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(NX.textSecondary)
                    .frame(width: 16)
            }
            VStack(alignment: .leading, spacing: 1) {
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
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: NX.Space.l) {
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

struct SectionTitle: View {
    var title: String
    var detail: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(NX.Font.sectionTitle)
            if let detail { Text(detail).font(NX.Font.callout).foregroundStyle(NX.textSecondary) }
            Spacer()
        }
        .padding(.top, NX.Space.xs)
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
            .overlay(Circle().strokeBorder(tone.color.opacity(0.35), lineWidth: 3).scaleEffect(1.9))
            .accessibilityHidden(true)
    }
}

struct StatusPill: View {
    var tone: Tone
    var text: String
    var compact = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: tone.symbol)
                .font(.system(size: compact ? 9 : 10, weight: .bold))
                .foregroundStyle(tone.color)
            Text(text)
                .font(compact ? NX.Font.micro : NX.Font.captionMedium)
                .foregroundStyle(NX.textPrimary)
                .lineLimit(1)
        }
        .padding(.horizontal, compact ? 6 : 8)
        .padding(.vertical, compact ? 2 : 3)
        .background(tone.color.opacity(0.13), in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(text)")
    }
}

struct SimulatedBadge: View {
    var compact = false

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "theatermasks.fill").font(.system(size: compact ? 8 : 9, weight: .bold))
            Text(compact ? L("SIM") : L("SIMULATED")).font(.system(size: compact ? 9 : 9.5, weight: .bold)).tracking(0.4)
        }
        .foregroundStyle(NX.simulated)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(NX.simulated.opacity(0.12), in: Capsule())
        .overlay(Capsule().strokeBorder(NX.simulated.opacity(0.35), lineWidth: 0.5))
        .help(L("Fictional data produced by Simulation mode. No real system was contacted."))
        .accessibilityLabel(L("Simulated data"))
    }
}

struct ProvenanceBadge: View {
    var provenance: DataProvenance

    private var tone: Color {
        switch provenance {
        case .official: NX.good
        case .localStatistics: NX.series(0)
        case .manualEntry: NX.series(2)
        case .imported: NX.series(6)
        case .estimated: NX.warning
        case .unknown: NX.unknown
        case .simulated: NX.simulated
        }
    }

    var body: some View {
        Text(provenance.title.uppercased())
            .font(.system(size: 9, weight: .bold))
            .tracking(0.3)
            .foregroundStyle(tone)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(tone.opacity(0.12), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .help(provenance.explanation)
            .accessibilityLabel(L("Source: %@", provenance.title))
    }
}

struct TagChip: View {
    var text: String

    var body: some View {
        Text(text)
            .font(NX.Font.captionMedium)
            .foregroundStyle(NX.textSecondary)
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
    var color: Color = NX.accent
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(NX.track)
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
    var height: CGFloat = 10

    var body: some View {
        GeometryReader { geo in
            let usable = max(0, geo.size.width - CGFloat(max(0, segments.count - 1)) * 2)
            HStack(spacing: 2) {
                ForEach(segments) { s in
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(s.color)
                        .frame(width: total > 0 ? max(0, usable * CGFloat(s.value / total)) : 0)
                }
                Spacer(minLength: 0)
            }
            .background(NX.track, in: RoundedRectangle(cornerRadius: 3, style: .continuous))
        }
        .frame(height: height)
        .animation(.smooth(duration: 0.35), value: segments.map(\.value))
    }
}

struct RingGauge<Center: View>: View {
    var fraction: Double?
    var color: Color
    var lineWidth: CGFloat = 7
    @ViewBuilder var center: Center

    var body: some View {
        ZStack {
            Circle().stroke(NX.track, lineWidth: lineWidth)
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
            Text(label).font(NX.Font.caption).foregroundStyle(NX.textSecondary)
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
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(color.opacity(0.13), in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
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
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(NX.textTertiary)
                .frame(width: 56, height: 56)
                .background(NX.track, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            VStack(spacing: 4) {
                Text(title).font(NX.Font.cardTitle)
                Text(message).font(NX.Font.callout).foregroundStyle(NX.textSecondary).multilineTextAlignment(.center).frame(maxWidth: 360)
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
        HStack(alignment: .top, spacing: NX.Space.s) {
            Image(systemName: tone.symbol).foregroundStyle(tone.color).font(.system(size: 13, weight: .semibold))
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
        .background(tone.color.opacity(0.08), in: RoundedRectangle(cornerRadius: NX.Radius.medium, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: NX.Radius.medium, style: .continuous).strokeBorder(tone.color.opacity(0.22), lineWidth: 1))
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

/// Hover highlight for list-like rows.
struct HoverHighlight: ViewModifier {
    @State private var hovering = false
    var radius: CGFloat = NX.Radius.medium

    func body(content: Content) -> some View {
        content
            .background(hovering ? NX.hover : .clear, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .onHover { hovering = $0 }
    }
}

extension View {
    func hoverHighlight(radius: CGFloat = NX.Radius.medium) -> some View { modifier(HoverHighlight(radius: radius)) }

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
