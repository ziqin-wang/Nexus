import Foundation

/// The colour a model keeps wherever it is shown: the family of its maker and a place in it. The
/// interface knows what the colours look like; who gets which one is settled here, from the recorded
/// usage alone, so that a model nobody has heard of yet has its own colour on the day it appears.
public struct ModelHue: Hashable, Sendable {
  public enum Family: Int, CaseIterable, Sendable {
    case anthropic, openai, google, other

    /// How many colours it has that are easily told apart.
    public var places: Int { self == .anthropic || self == .openai ? 5 : 3 }
    var hues: [ModelHue] { (0..<places).map { ModelHue(family: self, place: $0) } }

    init(_ model: String) {
      switch Vendor.maker(of: model) {
      case .anthropic?: self = .anthropic
      case .openai?: self = .openai
      case .google?: self = .google
      default: self = .other
      }
    }
  }
  public let family: Family
  public let place: Int

  public init(family: Family, place: Int) { (self.family, self.place) = (family, place) }

  /// No chart shows more days than this, so two models never share a colour in one.
  private static let window: TimeInterval = 32 * 86_400

  /// Goes through the history once, day by day. A new model takes the first free colour of its family;
  /// one is free again when nothing was seen of its model for longer than any chart shows. Where all are
  /// in use, another family lends one. Later usage never changes what was decided before, unless a model
  /// comes back after its colour has been passed on.
  static func assign(_ buckets: [UsageBucket]) -> [String: ModelHue] {
    var days = [Date: Set<String>]()
    for b in buckets where b.model != "unknown" { days[b.day, default: []].insert(b.model) }
    var hues = [String: ModelHue](), holders = [ModelHue: String](), seen = [String: Date]()
    for (day, models) in days.sorted(by: { $0.key < $1.key }) {
      let known = models.filter { m in hues[m].map { holders[$0] == m } ?? false }
      for m in known { seen[m] = day }
      for m in models.subtracting(known).sorted() {
        let family = Family(m), lenders = Family.allCases.reversed().filter { $0 != family }
        func lastUse(_ h: ModelHue) -> Date { holders[h].flatMap { seen[$0] } ?? .distantPast }
        func longestFree(_ all: [ModelHue]) -> ModelHue? {
          all.min { lastUse($0) < lastUse($1) }.flatMap { day.timeIntervalSince(lastUse($0)) > window ? $0 : nil }
        }
        let hue = longestFree(family.hues) ?? longestFree(lenders.flatMap(\.hues)) ?? family.hues.min { lastUse($0) < lastUse($1) }!
        (hues[m], holders[hue], seen[m]) = (hue, m, day)
      }
    }
    return hues
  }
}
