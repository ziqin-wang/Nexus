import Foundation
import Observation
import os

/// Languages NEXUS ships. Switchable at runtime without relaunching.
public enum AppLanguage: String, Codable, Sendable, CaseIterable, Identifiable {
    case english = "en"
    case simplifiedChinese = "zh-Hans"

    public var id: String { rawValue }

    /// Always shown in its own language so it is recognisable from either UI.
    public var nativeName: String {
        switch self {
        case .english: "English"
        case .simplifiedChinese: "简体中文"
        }
    }

    public var locale: Locale {
        switch self {
        case .english: Locale(identifier: "en_US")
        case .simplifiedChinese: Locale(identifier: "zh_Hans_CN")
        }
    }

    /// Default for a first launch: follow the system's preferred language.
    public static var systemDefault: AppLanguage {
        (Locale.preferredLanguages.first ?? "en").lowercased().hasPrefix("zh") ? .simplifiedChinese : .english
    }

    public var other: AppLanguage { self == .english ? .simplifiedChinese : .english }
}

/// Current UI language. Thread-safe and Observable: SwiftUI views that call `L(...)`
/// while rendering are invalidated automatically when the language changes.
public final class NXLocalization: Observable, @unchecked Sendable {
    public static let shared = NXLocalization()

    private let registrar = ObservationRegistrar()
    private let state = OSAllocatedUnfairLock<AppLanguage>(initialState: .english)

    public var language: AppLanguage {
        get {
            registrar.access(self, keyPath: \.language)
            return state.withLock { $0 }
        }
        set {
            guard newValue != state.withLock({ $0 }) else { return }
            registrar.withMutation(of: self, keyPath: \.language) {
                state.withLock { $0 = newValue }
            }
        }
    }

    public var locale: Locale { language.locale }

    public var calendar: Calendar {
        var c = Calendar.current
        c.locale = locale
        return c
    }

    /// Looks up `key` (the English source text) for the current language.
    public func translate(_ key: String) -> String {
        guard language == .simplifiedChinese else { return key }
        return ZhHans.table[key] ?? key
    }
}

/// Localises an English source string.
public func L(_ key: String) -> String {
    NXLocalization.shared.translate(key)
}

/// Localises a format string. Placeholders are `%@` (sequential) or `%1$@` (positional),
/// so translations may reorder arguments. Arguments are inserted verbatim.
public func L(_ key: String, _ args: Any...) -> String {
    NXText.format(L(key), args.map { "\($0)" })
}

/// Picks the singular or plural English key; Chinese maps both to the same text.
public func LP(_ singular: String, _ plural: String, _ count: Int) -> String {
    L(count == 1 ? singular : plural, count)
}

public enum NXText {
    public static func format(_ template: String, _ args: [String]) -> String {
        guard template.contains("%") else { return template }
        var out = ""
        var sequential = 0
        var i = template.startIndex
        while i < template.endIndex {
            let c = template[i]
            guard c == "%" else { out.append(c); i = template.index(after: i); continue }
            let next = template.index(after: i)
            guard next < template.endIndex else { out.append(c); break }
            if template[next] == "@" {
                out += sequential < args.count ? args[sequential] : ""
                sequential += 1
                i = template.index(after: next)
                continue
            }
            if template[next] == "%" {
                out.append("%")
                i = template.index(after: next)
                continue
            }
            // Positional: %N$@
            var j = next
            var digits = ""
            while j < template.endIndex, template[j].isNumber { digits.append(template[j]); j = template.index(after: j) }
            if !digits.isEmpty, j < template.endIndex, template[j] == "$" {
                let at = template.index(after: j)
                if at < template.endIndex, template[at] == "@", let n = Int(digits), n >= 1 {
                    out += n - 1 < args.count ? args[n - 1] : ""
                    i = template.index(after: at)
                    continue
                }
            }
            out.append(c)
            i = next
        }
        return out
    }
}

/// Text stored as a translation key plus arguments, so persisted items (events, check results)
/// render in whichever language is active when they are displayed.
public struct LocalizedText: Codable, Sendable, Hashable {
    public enum Arg: Codable, Sendable, Hashable {
        /// Inserted as-is (names, numbers, already-formatted values).
        case raw(String)
        /// An English key translated at display time.
        case key(String)
        /// A nested localized phrase.
        case text(LocalizedTextBox)
        /// A duration in seconds, formatted in the display language.
        case duration(Double)
    }

    public var key: String
    public var args: [Arg]

    public init(_ key: String, _ args: [Arg] = []) {
        self.key = key
        self.args = args
    }

    public init(_ key: String, raw: String...) {
        self.key = key
        self.args = raw.map { .raw($0) }
    }

    public var resolved: String {
        let values: [String] = args.map {
            switch $0 {
            case .raw(let s): s
            case .key(let k): L(k)
            case .text(let box): box.value.resolved
            case .duration(let s): NXFormat.duration(s)
            }
        }
        return NXText.format(L(key), values)
    }

    /// English rendering, used for logs that must not depend on UI language.
    public var english: String {
        let values: [String] = args.map {
            switch $0 {
            case .raw(let s): s
            case .key(let k): k
            case .text(let box): box.value.english
            case .duration(let s): "\(Int(s))s"
            }
        }
        return NXText.format(key, values)
    }
}

/// Indirection so `LocalizedText` can nest itself.
public final class LocalizedTextBox: Codable, Sendable, Hashable {
    public let value: LocalizedText
    public init(_ value: LocalizedText) { self.value = value }
    public static func == (a: LocalizedTextBox, b: LocalizedTextBox) -> Bool { a.value == b.value }
    public func hash(into h: inout Hasher) { h.combine(value) }
    public init(from decoder: Decoder) throws { value = try LocalizedText(from: decoder) }
    public func encode(to encoder: Encoder) throws { try value.encode(to: encoder) }
}

extension LocalizedText.Arg {
    public static func nested(_ t: LocalizedText) -> Self { .text(LocalizedTextBox(t)) }
}
