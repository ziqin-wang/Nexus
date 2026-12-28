import Foundation
import Testing

@testable import NexusCore

/// Every model keeps one colour, also the ones that do not exist yet.
@Suite struct ModelHueTests {
  func day(_ n: Int) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + Double(n) * 86_400) }
  func bucket(_ n: Int, _ model: String) -> UsageBucket { UsageBucket(day: day(n), source: .claude, model: model) }
  func hue(_ family: ModelHue.Family, _ place: Int) -> ModelHue { ModelHue(family: family, place: place) }

  @Test func theFirstUseDecides() {
    let hues = ModelHue.assign([
      bucket(3, "claude-new-6"), bucket(0, "claude-opus-5-5"), bucket(0, "claude-haiku-5-5"), bucket(1, "gpt-6.1-terra"),
      bucket(2, "gemini-4-pro"), bucket(2, "qwen-coder"), bucket(9, "claude-opus-5-5"), bucket(4, "unknown"),
    ])
    #expect(hues["claude-haiku-5-5"] == hue(.anthropic, 0) && hues["claude-opus-5-5"] == hue(.anthropic, 1) && hues["claude-new-6"] == hue(.anthropic, 2))
    #expect(hues["gpt-6.1-terra"] == hue(.openai, 0) && hues["gemini-4-pro"] == hue(.google, 0) && hues["qwen-coder"] == hue(.other, 0))
    #expect(hues["unknown"] == nil && hues.count == 6)
  }

  /// What is recorded later does not repaint what was there before.
  @Test func laterUsageChangesNothing() {
    let history = (0..<60).flatMap { n in (0..<4).map { bucket(n, "claude-\(n / 12 + $0)") } + [bucket(n, "gpt-\(n / 20)")] }
    var before = [String: ModelHue]()
    for n in 1..<60 {
      let hues = ModelHue.assign(history.filter { $0.day < day(n) }.shuffled())
      #expect(before.allSatisfy { hues[$0.key] == $0.value })
      before = hues
    }
  }

  /// Within the longest period a chart can show, no two models have the same colour.
  @Test func neighboursNeverLookAlike() {
    let history = (0..<120).flatMap { n in (0..<3).map { bucket(n, "claude-\(n / 8 + $0)") } + [bucket(n, "gpt-\(n / 9)")] }
    let hues = ModelHue.assign(history)
    for n in 0..<90 {
      let shown = Set(history.filter { $0.day >= day(n) && $0.day < day(n + 31) }.map(\.model))
      #expect(Set(shown.compactMap { hues[$0] }).count == shown.count, "days \(n) to \(n + 30)")
    }
    // A sixth model of one maker borrows from another family rather than look like one of the five.
    let six = ModelHue.assign((0..<6).map { bucket(0, "claude-\($0)") })
    #expect(Set(six.values).count == 6 && six.values.filter { $0.family == .anthropic }.count == 5 && six["claude-5"]?.family == .other)
  }

  /// The colour of a model that is no longer used goes to the next one. Should it come back, it gets another.
  @Test func coloursAreHandedOn() {
    let old = (0..<5).map { bucket($0, "claude-\($0)") }
    #expect(ModelHue.assign(old + [bucket(20, "claude-5")])["claude-5"]?.family == .other)
    let handed = old + [bucket(60, "claude-5")]
    #expect(ModelHue.assign(handed)["claude-5"] == hue(.anthropic, 0))
    let back = ModelHue.assign(handed + [bucket(61, "claude-0")])
    #expect(back["claude-5"] == hue(.anthropic, 0) && back["claude-0"] == hue(.anthropic, 1))
  }
}
