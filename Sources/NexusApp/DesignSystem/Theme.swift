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
    static let canvas = Color.dynamic(light: 0xF6F6F8, dark: 0x131315)
    static let surface = Color.dynamic(light: 0xFFFFFF, dark: 0x1C1C1F)
    static let surfaceRaised = Color.dynamic(light: 0xFBFBFC, dark: 0x232327)
    static let sunken = Color.dynamic(light: 0xEFEFF2, dark: 0x111113)
    static let track = Color.dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.06, darkAlpha: 0.08)
    static let hairline = Color.dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.08, darkAlpha: 0.08)
    static let hairlineStrong = Color.dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.14, darkAlpha: 0.14)
    static let hover = Color.dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.04, darkAlpha: 0.05)
    static let selection = Color.dynamic(light: 0x5468FF, dark: 0x8291FF, lightAlpha: 0.12, darkAlpha: 0.18)

    // MARK: Text
    static let textPrimary = Color.primary
    static let textSecondary = Color.secondary
    static let textTertiary = Color(nsColor: .tertiaryLabelColor)

    // MARK: Brand
    static let accent = Color.dynamic(light: 0x4F5FF0, dark: 0x8291FF)
    static let accentSoft = Color.dynamic(light: 0x4F5FF0, dark: 0x8291FF, lightAlpha: 0.10, darkAlpha: 0.16)
    static let brandInk = Color(hex: 0x0E1020)

    // MARK: Status (fixed across modes; always paired with an icon and a label)
    static let good = Color(hex: 0x0AAC23)
    static let warning = Color.dynamic(light: 0xE59A00, dark: 0xFBB315)
    static let serious = Color(hex: 0xF18A59)
    static let critical = Color(hex: 0xDC3C3D)
    static let unknown = Color.dynamic(light: 0x8E8E96, dark: 0x8A8A93)
    static let paused = Color.dynamic(light: 0x7C819A, dark: 0x9095AE)
    static let simulated = Color.dynamic(light: 0x8A55E6, dark: 0xB08CFA)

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
        static let micro = SwiftUI.Font.system(size: 10, weight: .semibold)
        static let mono = SwiftUI.Font.system(size: 12, design: .monospaced)
        static let monoSmall = SwiftUI.Font.system(size: 11, design: .monospaced)
        static let metricXL = SwiftUI.Font.system(size: 34, weight: .semibold, design: .rounded).monospacedDigit()
        static let metricL = SwiftUI.Font.system(size: 26, weight: .semibold, design: .rounded).monospacedDigit()
        static let metricM = SwiftUI.Font.system(size: 19, weight: .semibold, design: .rounded).monospacedDigit()
        static let metricS = SwiftUI.Font.system(size: 14, weight: .semibold, design: .rounded).monospacedDigit()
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
        case .neutral: "questionmark.circle"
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

    /// Utilisation tone for 0…1 load values.
    static func load(_ fraction: Double?, warn: Double = 0.8, crit: Double = 0.95) -> Tone {
        guard let f = fraction else { return .neutral }
        if f >= crit { return .critical }
        if f >= warn { return .warning }
        return .good
    }
}

extension FormatStyle where Self == Date.FormatStyle {
    /// Date style in the app's chosen language (Swift Charts ignores the SwiftUI locale environment).
    static var nxDateTime: Date.FormatStyle { Date.FormatStyle(locale: NXLocalization.shared.locale) }
}
