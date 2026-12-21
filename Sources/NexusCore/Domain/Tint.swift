import Foundation

/// Palette slot names; the UI maps them to the categorical palette so colours stay consistent.
/// (The name dates from the retired topology editor; subscriptions use it for their colour.)
public enum NodeTint: String, Codable, Sendable, CaseIterable, Hashable {
    case blue, orange, aqua, yellow, magenta, green, violet, red, graphite
}
