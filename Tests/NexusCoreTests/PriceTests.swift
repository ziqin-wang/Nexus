import Foundation
import Testing

@testable import NexusCore

/// Prices of models: layers, estimates for new releases, the two public lists and the update rhythm.
/// Everything here is fictional text in memory or in a temporary folder; nothing is downloaded.
@Suite struct PriceTests {
  let day = Date(timeIntervalSince1970: 1_800_000_000)

  func event(_ source: LocalSource, _ model: String, input: Int = 1_000_000, output: Int = 1_000_000) throws -> UsageEvent {
    let claude = source == .claude
    return UsageEvent(
      source: source, model: model, date: .now,
      counts: try Counts(
        claude
          ? ["input_tokens": input, "output_tokens": output, "cache_read_input_tokens": 0, "cache_creation_input_tokens": 0]
          : ["input_tokens": input, "output_tokens": output, "cached_input_tokens": 0, "cache_write_input_tokens": 0],
        claude: claude))
  }

  let liteLLM = """
    {"sample_spec": {"input_cost_per_token": 0, "litellm_provider": "one of the providers"},
     "claude-opus-7": {"litellm_provider": "anthropic", "mode": "chat", "input_cost_per_token": 4.0000000000000003e-06,
       "output_cost_per_token": 2e-05, "cache_read_input_token_cost": 2e-07, "cache_creation_input_token_cost": 5e-06,
       "cache_creation_input_token_cost_above_1hr": 9.9e-05},
     "vertex_ai/claude-opus-7": {"litellm_provider": "vertex_ai", "mode": "chat", "input_cost_per_token": 1, "output_cost_per_token": 1},
     "gpt-9-nova": {"litellm_provider": "openai", "mode": "responses", "input_cost_per_token": 3e-06, "output_cost_per_token": 1.2e-05,
       "cache_read_input_token_cost": 3e-07, "input_cost_per_token_above_272k_tokens": 6e-06,
       "output_cost_per_token_above_272k_tokens": 1.8e-05, "input_cost_per_token_above_272k_tokens_priority": 1},
     "gpt-free": {"litellm_provider": "openai", "mode": "chat", "input_cost_per_token": 0, "output_cost_per_token": 0},
     "gpt-picture": {"litellm_provider": "openai", "mode": "image_generation", "input_cost_per_token": 1e-06, "output_cost_per_token": 1e-06}}
    """
  let modelsDev = """
    {"anthropic": {"models": {"claude-opus-7": {"cost": {"input": 4, "output": 20, "cache_read": 0.2, "cache_write": 5}}}},
     "openai": {"models": {"gpt-9-nova": {"cost": {"input": 3, "output": 12, "cache_read": 0.3,
       "tiers": [{"input": 6, "output": 18, "tier": {"type": "context", "size": 272000}}],
       "context_over_200k": {"input": 6, "output": 18}}}, "gpt-none": {"name": "No cost"}}},
     "other": {"models": {"x": {"cost": {"input": 1, "output": 1}}}}}
    """

  @Test func namesSplitIntoLineAndVersion() {
    for (id, line, version) in [
      ("claude-opus-5-6", "claude-opus", [5, 6]), ("claude-haiku-4-5-20251001", "claude-haiku", [4, 5]),
      ("claude-3-5-sonnet-latest", "claude-sonnet", [3, 5]), ("gpt-6.3-astra", "gpt-astra", [6, 3]),
      ("gpt-6-luna", "gpt-luna", [6]), ("gpt-5.1-codex-mini-2026-01-15", "gpt-codex-mini", [5, 1]),
      ("claude-opus-5-6[1m]", "claude-opus", [5, 6]),
    ] {
      let name = ModelName(id)
      #expect(name.line == line && name.version == version, "\(id)")
    }
  }

  @Test func aNewReleaseIsEstimatedFromItsLine() throws {
    let book = try PriceBook.bundled()
    let next = try event(.claude, "claude-opus-9-1")
    #expect(book.cost(next) == book.cost(try event(.claude, "claude-opus-5-6")) && book.isEstimated(next))
    #expect(book.price(.claude, "claude-opus-9-1")?.basis == "claude-opus-5-6")
    #expect(book.price(.codex, "gpt-7-sol")?.basis == "gpt-6.2-sol")
    // Between two known releases the earlier one counts; a dated ID is the model itself.
    #expect(book.price(.codex, "gpt-6.2.5-astra")?.basis == "gpt-6.2-astra")
    #expect(book.price(.claude, "claude-haiku-4-5-20251001")?.origin == .official)
    // Another kind of model is never guessed, nor one of the other tool.
    #expect(book.price(.claude, "claude-saga-1") == nil && book.price(.codex, "gpt-7-sol-mini") == nil)
    #expect(book.price(.codex, "claude-opus-9") == nil)
  }

  @Test func bothPublicListsAreUnderstood() throws {
    for text in [liteLLM, modelsDev] {
      let entries = try PriceFeed.parse(Data(text.utf8), checked: day)
      #expect(entries.map(\.model) == ["claude-opus-7", "gpt-9-nova"])
      let opus = try #require(entries.first), nova = try #require(entries.last)
      // The implausible one-hour rate in the first list is replaced by twice the input price.
      #expect(opus.standard == .init(input: 4, output: 20, cached: Decimal(string: "0.2")!, shortWrite: 5, longWrite: 8))
      #expect(nova.threshold == 272_000 && nova.extended?.input == 6 && nova.extended?.output == 18 && nova.verified == "2027-01-15")
    }
    for bad in ["{}", "[]", "not json", #"{"claude-x": {"litellm_provider": "anthropic", "input_cost_per_token": 1e-6, "output_cost_per_token": 1e-6}}"#] {
      #expect(throws: (any Error).self) { _ = try PriceFeed.parse(Data(bad.utf8), checked: day) }
    }
  }

  @Test func theNewestPriceWinsAndTheUsersOwnAlways() throws {
    let list = OnlinePrices(fetched: day, provider: "Test", entries: try PriceFeed.parse(Data(liteLLM.utf8), checked: day))
    let own = CustomPrice(source: .claude, model: "claude-opus-7", input: 1, output: 2, cached: 0)
    let before = try PriceBook.bundled()
    let online = PriceBook(bundled: try .bundled(), online: list)
    let mine = PriceBook(bundled: try .bundled(), online: list, custom: [own])
    #expect(before.price(.claude, "claude-opus-7")?.origin == .estimated)
    #expect(online.price(.claude, "claude-opus-7")?.origin == .online && online.updated == day)
    #expect(mine.price(.claude, "claude-opus-7")?.origin == .custom)
    #expect(mine.cost(try event(.claude, "claude-opus-7")) == 3)
    // The version changes with every layer, which is what makes the index price everything again.
    #expect(Set([before.version, online.version, mine.version]).count == 3)
  }

  @Test func anUnchangedPriceKeepsTheCheckedRow() throws {
    let same = modelsDev.replacingOccurrences(of: "claude-opus-7", with: "claude-opus-5-6")
    let changed = same.replacingOccurrences(of: #""input": 4, "output": 20"#, with: #""input": 3, "output": 15"#)
    func book(_ text: String) throws -> PriceBook {
      PriceBook(bundled: try .bundled(), online: OnlinePrices(fetched: day, provider: "Test", entries: try PriceFeed.parse(Data(text.utf8), checked: day)))
    }
    #expect(try book(same).price(.claude, "claude-opus-5-6")?.origin == .official)
    let new = try #require(try book(changed).price(.claude, "claude-opus-5-6"))
    #expect(new.origin == .online && new.input == 3 && new.longWrite == 6)
  }

  /// Until 1.5 a new model caused a download at once, which told the outside when one was first used.
  @Test func updatesKeepTheirRhythmWhateverIsUsed() {
    var s = PriceSchedule()
    #expect(!s.isDue(day))  // only once the user has allowed it
    s.automatic = true
    #expect(s.isDue(day))
    s.attempt = day
    func due(after hours: Double) -> Bool { s.isDue(day.addingTimeInterval(hours * 3_600)) }
    #expect(!due(after: 23.9) && due(after: 24.1))
    // After failures sooner, but less and less often.
    for (failures, hours) in [(1, 1.0), (2, 2), (4, 8), (9, 24)] {
      s.failures = failures
      #expect(!due(after: hours - 0.1) && due(after: hours + 0.1), "\(failures)")
    }
  }

  /// A damaged file must not stop the statistics.
  @Test func theIndexUsesEveryPriceFile() async throws {
    let logs = makeTempDirectory(), folder = makeTempDirectory()
    let stamp = Date.now.formatted(.iso8601)
    let line = #"{"timestamp":"\#(stamp)","type":"assistant","message":{"model":"claude-opus-7","id":"r1","usage":{"input_tokens":1000000,"output_tokens":0,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}"#
    try Data((line + "\n").utf8).write(to: logs.appendingPathComponent("a.jsonl"))
    let index = UsageIndex(directory: folder, roots: [.claude: logs]), files = JSONFileStore(directory: folder)
    var s = try await index.scan()
    #expect(s.buckets.first?.estimated == 1 && s.modelsWithoutPrice.map(\.model) == ["claude-opus-7"])
    try files.write(Data("{".utf8), PriceFile.online)
    s = try await index.update([])
    #expect(s.buckets.first?.priced == 1)
    let list = OnlinePrices(fetched: day, provider: "Test", entries: try PriceFeed.parse(Data(liteLLM.utf8), checked: day))
    try files.write(try files.encode(list), PriceFile.online)
    s = try await index.update([])
    #expect(s.modelsWithoutPrice.isEmpty && s.pricesUpdated == day && s.buckets.first?.cost == 4 && s.buckets.first?.estimated == 0)
    try files.write(try files.encode([CustomPrice(source: .claude, model: "claude-opus-7", input: 7, output: 7, cached: 1)]), PriceFile.custom)
    s = try await index.update([])
    #expect(s.buckets.first?.cost == 7 && s.recent.first?.cost == 7)
  }
}
