import SwiftUI
import AppKit
import NexusCore

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(nsColor: NSColor(hex: hex, alpha: alpha))
    }

    /// A colour that resolves per appearance (light/dark), including vibrant variants.
    static func dynamic(light: UInt32, dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua, .vibrantLight, .vibrantDark]).map { $0 == .darkAqua || $0 == .vibrantDark } ?? false
            return isDark ? NSColor(hex: dark, alpha: darkAlpha) : NSColor(hex: light, alpha: lightAlpha)
        })
    }
}

/// NEXUS design tokens. See DESIGN_SYSTEM.md.
enum NX {
    // MARK: Surfaces
    /// The page itself. Content sits directly on it; a panel is used only to hold something together.
    static let canvas = Color.dynamic(light: 0xFFFFFF, dark: 0x18181B)
    /// A panel: one quiet step away from the page, without border or shadow.
    static let surface = Color.dynamic(light: 0xF6F6F7, dark: 0x212125)
    /// A control or a card lying on a panel.
    static let raised = Color.dynamic(light: 0xFFFFFF, dark: 0x2B2B30)
    static let track = Color.dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.07, darkAlpha: 0.10)
    static let hairline = Color.dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.08, darkAlpha: 0.09)
    static let hairlineStrong = Color.dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.15, darkAlpha: 0.17)
    static let hover = Color.dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.04, darkAlpha: 0.055)
    static let selection = Color.dynamic(light: 0x3D52D5, dark: 0x8FA0FF, lightAlpha: 0.09, darkAlpha: 0.17)

    // MARK: Ink
    static let textPrimary = Color.primary
    static let textSecondary = Color.dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.58, darkAlpha: 0.62)
    static let textTertiary = Color.dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.42, darkAlpha: 0.42)

    // MARK: Accent (the one colour that means "act here" or "selected")
    static let accent = Color.dynamic(light: 0x3D52D5, dark: 0x8FA0FF)
    /// Text on a filled accent shape.
    static let onAccent = Color.dynamic(light: 0xFFFFFF, dark: 0x15161C)

    // MARK: Data (every quantity without an identity or status of its own: meters, rings, bars, lines)
    /// One hue next to the brand's, so a chart never reads as a stray white or black line.
    static let data = Color.dynamic(light: 0x5B6EE1, dark: 0x7D8FF2)
    /// The second line where two share a chart (read and write, processor and memory).
    static let dataSecond = Color.dynamic(light: 0x00B894, dark: 0x00A888)
    /// The same quantity when it is expected rather than measured.
    static let dataSoft = Color.dynamic(light: 0xC6CDF6, dark: 0x3F4879)

    // MARK: Status (fixed across modes; always paired with an icon and a label)
    static let good = Color(hex: 0x0AAC23)
    static let warning = Color.dynamic(light: 0xE59A00, dark: 0xFBB315)
    static let serious = Color(hex: 0xF18A59)
    static let critical = Color(hex: 0xDC3C3D)
    /// `good` dark enough for small text.
    static let goodText = Color.dynamic(light: 0x0B7D22, dark: 0x45CC5E)
    static let unknown = Color.dynamic(light: 0x8E8E96, dark: 0x8A8A93)
    static let paused = Color.dynamic(light: 0x7C819A, dark: 0x9095AE)
    static let simulated = Color.dynamic(light: 0x7A5AC8, dark: 0xB08CFA)

    // MARK: Categorical series (validated order; assign by entity, never by rank)
    static let series: [Color] = [
        .dynamic(light: 0x257DE0, dark: 0x338CED), // 1 blue
        .dynamic(light: 0xF47230, dark: 0xE76624), // 2 orange
        .dynamic(light: 0x00B894, dark: 0x00A888), // 3 aqua
        .dynamic(light: 0xF2A600, dark: 0xD28E05), // 4 yellow
        .dynamic(light: 0xEE7FAC, dark: 0xE24D8B), // 5 magenta
        .dynamic(light: 0x008A17, dark: 0x0AAC23), // 6 green
        .dynamic(light: 0x6A4CE2, dark: 0x9887EF), // 7 violet
        .dynamic(light: 0xEC4647, dark: 0xEB6263), // 8 red
    ]

    static func series(_ i: Int) -> Color { series[((i % series.count) + series.count) % series.count] }

    static func tint(_ t: NodeTint) -> Color {
        switch t {
        case .blue: series[0]
        case .orange: series[1]
        case .aqua: series[2]
        case .yellow: series[3]
        case .magenta: series[4]
        case .green: series[5]
        case .violet: series[6]
        case .red: series[7]
        case .graphite: .dynamic(light: 0x5E6270, dark: 0x9A9EAD)
        }
    }

    // MARK: Spacing & shape
    enum Space {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
    }

    enum Radius {
        static let small: CGFloat = 6
        static let medium: CGFloat = 9
        static let card: CGFloat = 12
    }

    // MARK: Type
    enum Font {
        static let pageTitle = SwiftUI.Font.system(size: 22, weight: .semibold)
        static let sectionTitle = SwiftUI.Font.system(size: 15, weight: .semibold)
        static let cardTitle = SwiftUI.Font.system(size: 13, weight: .semibold)
        static let body = SwiftUI.Font.system(size: 13)
        static let bodyMedium = SwiftUI.Font.system(size: 13, weight: .medium)
        static let callout = SwiftUI.Font.system(size: 12)
        static let caption = SwiftUI.Font.system(size: 11)
        static let captionMedium = SwiftUI.Font.system(size: 11, weight: .medium)
        static let micro = SwiftUI.Font.system(size: 10, weight: .medium)
        static let mono = SwiftUI.Font.system(size: 12, design: .monospaced)
        static let monoSmall = SwiftUI.Font.system(size: 11, design: .monospaced)
        /// Figures: the text face at medium weight, digits of equal width so changing values stay put.
        static let hero = SwiftUI.Font.system(size: 40, weight: .medium).monospacedDigit()
        static let metricL = SwiftUI.Font.system(size: 26, weight: .medium).monospacedDigit()
        static let metricM = SwiftUI.Font.system(size: 19, weight: .medium).monospacedDigit()
        static let metricS = SwiftUI.Font.system(size: 14, weight: .medium).monospacedDigit()
    }
}

/// Semantic status used across modules. Colour is never the only carrier: every tone has a symbol.
enum Tone: Equatable {
    case good, warning, serious, critical, info, neutral, paused, simulated

    var color: Color {
        switch self {
        case .good: NX.good
        case .warning: NX.warning
        case .serious: NX.serious
        case .critical: NX.critical
        case .info: NX.accent
        case .neutral: NX.unknown
        case .paused: NX.paused
        case .simulated: NX.simulated
        }
    }

    var symbol: String {
        switch self {
        case .good: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .serious: "exclamationmark.circle.fill"
        case .critical: "xmark.octagon.fill"
        case .info: "info.circle.fill"
        case .neutral: "circle.dotted"
        case .paused: "pause.circle.fill"
        case .simulated: "theatermasks.fill"
        }
    }

    init(_ severity: EventSeverity) {
        switch severity {
        case .info: self = .info
        case .warning: self = .warning
        case .critical: self = .critical
        }
    }

    /// Colour of a load meter: the data hue until the value deserves attention.
    static func load(_ fraction: Double?, warn: Double = 0.8, crit: Double = 0.95) -> Color {
        guard let f = fraction, f >= warn else { return NX.data }
        return f >= crit ? NX.critical : NX.warning
    }
}

extension FormatStyle where Self == Date.FormatStyle {
    /// Date style in the app's chosen language (Swift Charts ignores the SwiftUI locale environment).
    static var nxDateTime: Date.FormatStyle { Date.FormatStyle(locale: NXLocalization.shared.locale) }
}
