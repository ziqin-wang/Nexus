import CryptoKit
import Foundation
import Testing

@testable import NexusCore

/// How prices change over time and who is believed: checked tables, the two public lists, signed
/// packages, exchange rates. All tables are fictional and in memory; nothing is downloaded.
@Suite struct PriceHistoryTests {
  static func rates(_ input: Decimal, _ output: Decimal, _ cached: Decimal) -> PriceRegistry.Rates {
    .init(input: input, output: output, cached: cached, shortWrite: input * Decimal(string: "1.25")!, longWrite: input * 2)
  }
  /// A model as a list states it on one day.
  static func entry(
    _ model: String, _ input: Decimal, _ output: Decimal, _ cached: Decimal = 1, vendor: Vendor = .anthropic, on day: String, since: String? = nil,
    past: [PriceRegistry.Past]? = nil
  ) -> PriceRegistry.Entry {
    .init(
      provider: vendor, model: model, displayName: model, source: "https://example.invalid", effective: since ?? day, verified: day,
      conditions: "Test", unit: "USD/MTok", standard: rates(input, output, cached), threshold: nil, extended: nil, past: past)
  }
  static func list(_ day: String, _ entries: PriceRegistry.Entry...) -> OnlinePrices {
    OnlinePrices(fetched: PriceDay.date(day)!, provider: "Test", entries: entries)
  }
  /// The checked table of all tests: one model at 4/20, checked on the first of January.
  let checked = PriceRegistry(version: "test", entries: [entry("claude-nova-1", 4, 20, on: "2027-01-01", since: "2026-06-01")])

  func event(_ model: String = "claude-nova-1", on day: String, input: Int = 1_000_000, output: Int = 0, source: LocalSource = .claude) -> UsageEvent {
    let both = input + output
    return UsageEvent(
      source: source, model: model, date: PriceDay.date(day)!.addingTimeInterval(43_200),
      counts: Counts(input: input, output: output, cached: 0, write: 0, reasoning: nil, total: both))
  }
  func book(_ online: OnlinePrices?, now: String, _ valuation: PriceValuation = .atUse) -> PriceBook {
    PriceBook(bundled: checked, online: online, valuation: valuation, now: PriceDay.date(now)!)
  }

  // MARK: Changes in the public lists

  /// Both lists state a new price: it applies from the day it was first seen, older usage keeps the old one.
  @Test func aNewPriceAppliesFromTheDayItWasSeen() throws {
    func both(_ day: String, _ input: Decimal) -> OnlinePrices {
      Self.list(day, Self.entry("claude-nova-1", input, input * 5, on: day)).merged(with: Self.list(day, Self.entry("claude-nova-1", input, input * 5, on: day)))
    }
    let first = both("2027-02-01", 4).continuing(nil), second = both("2027-02-10", 3).continuing(first)
    let third = both("2027-02-20", 3).continuing(second)
    let b = book(third, now: "2027-02-20")
    #expect(b.cost(event(on: "2027-01-15")) == 4 && b.cost(event(on: "2027-02-09")) == 4)
    #expect(b.cost(event(on: "2027-02-10")) == 3 && b.cost(event(on: "2027-02-19")) == 3)
    let price = try #require(b.price(.claude, "claude-nova-1"))
    #expect(price.origin == .online && price.effective == "2027-02-10" && price.changes.map(\.day) == ["2027-02-10"] && price.changes.first?.input == 4)
    // The other way to look at it: everything at today's price.
    let now = book(third, now: "2027-02-20", .current)
    #expect(now.cost(event(on: "2027-01-15")) == 3 && now.version != b.version)
    #expect(b.withheld.isEmpty)
  }

  @Test func contradictingListsChangeNothing() {
    var last = Self.list("2027-02-01", Self.entry("claude-nova-1", 4, 20, on: "2027-02-01"))
      .merged(with: Self.list("2027-02-01", Self.entry("claude-nova-1", 4, 20, on: "2027-02-01"))).continuing(nil)
    for day in ["2027-02-10", "2027-02-20", "2027-03-30"] {
      last = Self.list(day, Self.entry("claude-nova-1", 4, 20, on: day)).merged(with: Self.list(day, Self.entry("claude-nova-1", 2, 10, on: day)))
        .continuing(last)
      let b = book(last, now: day)
      #expect(b.cost(event(on: day)) == 4 && b.withheld == ["claude-nova-1"], "\(day)")
    }
    // The other list follows: now it is a price, and it began when it was first seen.
    let day = "2027-04-02"
    last = Self.list(day, Self.entry("claude-nova-1", 2, 10, on: day)).merged(with: Self.list(day, Self.entry("claude-nova-1", 2, 10, on: day))).continuing(last)
    let b = book(last, now: day)
    #expect(b.cost(event(on: "2027-02-09")) == 4 && b.cost(event(on: "2027-02-10")) == 2 && b.withheld.isEmpty)
  }

  @Test func oneListAloneIsBelievedAfterAWeek() {
    var last = Self.list("2027-02-01", Self.entry("claude-nova-1", 4, 20, on: "2027-02-01")).continuing(nil)
    for (day, cost, held) in [("2027-02-10", 4, true), ("2027-02-16", 4, true), ("2027-02-17", 3, false)] {
      last = Self.list(day, Self.entry("claude-nova-1", 3, 15, on: day)).continuing(last)
      let b = book(last, now: day)
      #expect(b.cost(event(on: day)) == Decimal(cost) && b.withheld.isEmpty != held, "\(day)")
    }
    #expect(book(last, now: "2027-02-17").cost(event(on: "2027-02-10")) == 3)
    // The same for a list that differs from the checked table from the first download on.
    let fresh = Self.list("2027-02-10", Self.entry("claude-nova-1", 3, 15, on: "2027-02-10")).continuing(nil)
    #expect(book(fresh, now: "2027-02-10").cost(event(on: "2027-02-10")) == 4 && book(fresh, now: "2027-02-10").withheld == ["claude-nova-1"])
    let later = Self.list("2027-02-18", Self.entry("claude-nova-1", 3, 15, on: "2027-02-18")).continuing(fresh)
    #expect(book(later, now: "2027-02-18").cost(event(on: "2027-02-18")) == 3)
  }

  /// Another unit or a slip of the decimal point does not become true by being repeated.
  @Test func jumpsNeedBothLists() {
    var last: OnlinePrices?
    for day in ["2027-02-01", "2027-02-20", "2027-05-01"] {
      last = Self.list(day, Self.entry("claude-nova-1", Decimal(string: "0.000004")!, Decimal(string: "0.00002")!, 0, on: day)).continuing(last)
      let b = book(last, now: day)
      #expect(b.cost(event(on: day)) == 4 && b.withheld == ["claude-nova-1"], "\(day)")
    }
    let day = "2027-05-02", cut = Decimal(string: "0.3")!
    let agreed = Self.list(day, Self.entry("claude-nova-1", cut, cut * 5, 0, on: day)).merged(with: Self.list(day, Self.entry("claude-nova-1", cut, cut * 5, 0, on: day)))
    #expect(book(agreed.continuing(last), now: day).cost(event(on: day)) == cut)
  }

  /// Lists that still state the price before the check, or an earlier one, have not seen a change since.
  @Test func aListThatIsBehindChangesNothing() {
    let old = PriceRegistry.Past(from: "2026-06-01", until: "2027-03-01", standard: Self.rates(2, 10, 1))
    let table = PriceRegistry(version: "test", entries: [Self.entry("claude-nova-1", 4, 20, on: "2027-01-01", since: "2027-03-01", past: [old])])
    var last: OnlinePrices?
    for (day, cost) in [("2027-02-01", 2), ("2027-02-28", 2), ("2027-03-01", 4), ("2027-04-01", 4)] {
      let same = Self.list(day, Self.entry("claude-nova-1", 2, 10, on: day))
      last = same.merged(with: same).continuing(last)
      let b = PriceBook(bundled: table, online: last, now: PriceDay.date(day)!)
      #expect(b.cost(event(on: day)) == Decimal(cost) && b.price(.claude, "claude-nova-1")?.origin == .official, "\(day)")
    }
    // Downloaded for the first time after the change, by someone who never saw the old price in time.
    let same = Self.list("2027-04-01", Self.entry("claude-nova-1", 2, 10, on: "2027-04-01"))
    let b = PriceBook(bundled: table, online: same.merged(with: same).continuing(nil), now: PriceDay.date("2027-04-01")!)
    #expect(b.cost(event(on: "2027-04-01")) == 4 && b.withheld == ["claude-nova-1"])
  }

  /// An announced price needs no update of any kind on the day it comes into force.
  @Test func announcedPricesComeIntoForceByThemselves() throws {
    let before = PriceBook(bundled: try .bundled(), now: PriceDay.date("2026-12-31")!)
    let after = PriceBook(bundled: try .bundled(), now: PriceDay.date("2027-01-01")!)
    #expect(before.expires == PriceDay.date("2027-01-01") && after.expires == PriceDay.date("2027-03-01") && before.version != after.version)
    let shown = try #require(before.price(.gemini, "gemini-3.8-flash")), then = try #require(after.price(.gemini, "gemini-3.8-flash"))
    #expect(shown.input == Decimal(string: "0.75") && shown.next?.day == "2027-01-01" && shown.next?.input == Decimal(string: "1.5") && shown.changes.isEmpty)
    #expect(then.input == Decimal(string: "1.5") && then.next == nil && then.changes.map(\.day) == ["2027-01-01"])
    for (day, cost) in [("2026-12-31", "0.75"), ("2027-01-01", "1.5")] {
      #expect(before.cost(event("gemini-3.8-flash", on: day, source: .gemini)) == Decimal(string: cost), "\(day)")
    }
    // At today's price: today's, not the one that is still to come.
    let current = PriceBook(bundled: try .bundled(), valuation: .current, now: PriceDay.date("2026-12-31")!)
    #expect(current.cost(event("gemini-3.8-flash", on: "2026-06-01", source: .gemini)) == Decimal(string: "0.75"))
  }

  @Test func aModelThatLeavesTheListsKeepsItsPrice() {
    let first = Self.list("2027-02-01", Self.entry("claude-comet-1", 1, 5, on: "2027-02-01"), Self.entry("claude-nova-1", 4, 20, on: "2027-02-01")).continuing(nil)
    let second = Self.list("2027-02-10", Self.entry("claude-nova-1", 4, 20, on: "2027-02-10")).continuing(first)
    #expect(book(second, now: "2027-02-10").cost(event("claude-comet-1", on: "2027-02-09")) == 1)
  }

  // MARK: The checked table

  /// Dates and steps taken from the release notes and price pages of the vendors.
  @Test func theShippedTableKnowsItsHistory() throws {
    let b = PriceBook(bundled: try .bundled(), now: PriceDay.date("2027-06-01")!)
    func cost(_ model: String, _ day: String, input: Int = 1_000_000, cached: Int = 0, _ source: LocalSource = .claude, _ modes: UsageModes = []) -> PriceBook.Quote? {
      var e = event(model, on: day, input: input, source: source)
      e.counts.cached = cached
      e.counts.total = source.inputIncludesCache ? input : input + cached
      e.modes = modes
      return b.quote(e)
    }
    func usd(_ text: String, estimated: Bool = false) -> PriceBook.Quote { .init(amount: Decimal(string: text)!, estimated: estimated) }
    // Reading the cache of Sonnet 5.5 became cheaper nine days after its launch.
    #expect(cost("claude-sonnet-5-5", "2026-10-06", input: 0, cached: 1_000_000) == usd("0.2"))
    #expect(cost("claude-sonnet-5-5", "2026-10-07", input: 0, cached: 1_000_000) == usd("0.1"))
    // Long prompts of Opus 4.6 cost twice as much until its long context became generally available.
    #expect(cost("claude-opus-4-6", "2026-03-12") == usd("10") && cost("claude-opus-4-6", "2026-03-12", input: 200_000) == usd("1"))
    #expect(cost("claude-opus-4-6", "2026-03-13") == usd("5"))
    // GPT-5.6 Sol: launch price, promotion, days whose price nobody has published, price since.
    let small = 100_000
    for (day, amount, estimated) in [
      ("2026-08-20", "0.5", false), ("2026-08-21", "0.4", false), ("2026-11-20", "0.4", false), ("2026-11-25", "0.4", true), ("2026-11-30", "0.5", false),
    ] { #expect(cost("gpt-5.6-sol", day, input: small, .codex) == usd(amount, estimated: estimated), "\(day)") }
    // The fastest service level doubles its surcharge in March.
    #expect(cost("gpt-6.2-sol", "2027-02-28", input: small, .codex, .ultrafast) == usd("0.6"))
    #expect(cost("gpt-6.2-sol", "2027-03-01", input: small, .codex, .ultrafast) == usd("1.2"))
    #expect(cost("gpt-6.2-sol", "2027-03-01", input: small, .codex, .fast) == usd("0.4"))
  }

  /// Every vendor has rules of its own; none is carried over to another one.
  @Test func longPromptsFollowEachModelsOwnRule() throws {
    let b = try PriceBook.bundled()
    for (source, model, limit, below, above) in [
      (LocalSource.codex, "gpt-6.2-sol", 272_000, "2", "4"), (.codex, "gpt-6-luna", 272_000, "0.1", "0.2"),
      (.claude, "claude-haiku-5-5", 100_000, "0.1", "0.5"), (.gemini, "gemini-3.1-pro-preview", 200_000, "2", "4"),
      (.claude, "claude-opus-5-6", 900_000, "4", "4"), (.codex, "gpt-5.3-codex", 390_000, "1.75", "1.75"),
    ] {
      for (tokens, rate) in [(limit, below), (limit + 1, above)] {
        #expect(b.cost(event(model, on: "2026-12-26", input: tokens, source: source)) == Decimal(tokens) * Decimal(string: rate)! / 1_000_000, "\(model) \(tokens)")
      }
      // Several calls of one response: the longest single prompt decides, not their sum.
      var parts = event(model, on: "2026-12-26", input: limit * 2, source: source)
      parts.context = limit
      #expect(b.cost(parts) == Decimal(limit * 2) * Decimal(string: below)! / 1_000_000, "\(model)")
    }
  }

  @Test func serviceLevelsChangeThePrice() throws {
    let b = try PriceBook.bundled()
    func quote(_ model: String, _ modes: UsageModes, searches: Int? = nil) -> PriceBook.Quote? {
      var e = event(model, on: "2026-12-26")
      (e.modes, e.searches) = (modes, searches)
      return b.quote(e)
    }
    #expect(quote("claude-opus-5-6", .fast) == .init(amount: 8, estimated: false) && quote("claude-opus-5-6", .batch) == .init(amount: 2, estimated: false))
    #expect(quote("claude-opus-5-6", .usOnly) == .init(amount: Decimal(string: "4.4")!, estimated: false))
    #expect(quote("claude-opus-5-6", [.fast, .usOnly]) == .init(amount: Decimal(string: "8.8")!, estimated: false))
    #expect(quote("claude-opus-5-6", [], searches: 3) == .init(amount: Decimal(string: "4.03")!, estimated: false))
    #expect(quote("claude-opus-5-6", .free) == .init(amount: 0, estimated: false))
    // A level this version does not know, or one without a published price for this model.
    #expect(quote("claude-opus-5-6", .other)?.estimated == true && quote("claude-sonnet-5-6", .fast)?.estimated == true)
  }

  /// Older Codex logs leave out cache writes. Where those cost extra, the result is an estimate.
  @Test func missingCacheWritesAreOnlyAnEstimateWhereTheyCostExtra() throws {
    let b = try PriceBook.bundled()
    for (model, estimated) in [("gpt-5.4", false), ("gpt-5.3-codex", false), ("gpt-6.2-sol", true)] {
      var e = event(model, on: "2026-12-26", input: 1000, output: 10, source: .codex)
      e.counts.write = nil
      #expect(b.quote(e)?.estimated == estimated, "\(model)")
    }
  }

  // MARK: Who sells a model

  @Test func resoldModelsAreEstimatesAndUnknownOnesStayUnpriced() throws {
    let b = try PriceBook.bundled()
    func ref(_ text: String) throws -> ModelRef { try #require(ModelRef.parse(text)) }
    for (logged, id, seller, basis) in [
      ("us.anthropic.claude-opus-5-6-20261221-v1:0", "claude-opus-5-6", Vendor.bedrock, "claude-opus-5-6"),
      ("arn:aws:bedrock:us-east-1:123456789012:inference-profile/us.anthropic.claude-opus-5-6-v1:0", "claude-opus-5-6", .bedrock, "claude-opus-5-6"),
      ("claude-opus-5-6@20261221", "claude-opus-5-6", .vertex, "claude-opus-5-6"), ("openrouter/anthropic/claude-opus-5.6", "claude-opus-5.6", .other, "claude-opus-5-6"),
      ("/Users/someone/models/qwen-4.gguf", "qwen-4.gguf", .other, nil), ("my-own-model", "my-own-model", nil, nil),
    ] as [(String, String, Vendor?, String?)] {
      let r = try ref(logged)
      #expect(r.id == id && r.seller == seller, "\(logged): \(r)")
      #expect(!r.raw.contains("/") && !r.raw.contains("123456789012"), "\(r.raw)")
      let price = b.price(.claude, r.id, raw: r.raw, seller: r.seller)
      #expect(price?.basis == basis && (price == nil || price?.origin == .estimated), "\(logged)")
    }
    // Names of the vendor itself, however they are decorated, are the model.
    for logged in ["claude-opus-5-6", "claude-opus-5-6-20261221", "claude-opus-5-6[1m]", "Claude-Opus-5-6"] {
      #expect(b.price(.claude, try ref(logged).id)?.origin == .official, "\(logged)")
    }
    // Similar names are other models: at most an estimate within the same line, never a known price.
    for other in ["claude-opus-5-6-mini", "gpt-6.2-sol-nano", "gpt-oss-240b", "o9-preview"] {
      #expect(b.price(other.hasPrefix("claude") ? .claude : .codex, other) == nil, "\(other)")
    }
  }

  // MARK: Signed packages

  struct Signer {
    let key = Curve25519.Signing.PrivateKey()
    var publicKey: Data { key.publicKey.rawRepresentation }
    func package(_ table: PriceRegistry) throws -> Data {
      let payload = try JSONEncoder().encode(table)
      return try JSONEncoder().encode(PricePackage(payload: payload, signature: key.signature(for: payload)))
    }
  }

  /// Written and signed by `Scripts/prices/build.py` with a key that no longer exists: what the price job
  /// makes, the app can read.
  @Test func packagesOfThePriceJobOpen() throws {
    let key = Data(base64Encoded: "vROSdSGqtLMCQeizeA8pS6Ga3CbMzdYGicok1wVdGMQ=")!
    let data = try JSONSerialization.data(
      withJSONObject: ["format": 1, "payload": Self.built.filter { !$0.isWhitespace }, "signature": Self.signature] as [String: Any])
    let table = try PricePackage.open(data, key: key, now: Date(timeIntervalSince1970: 1_798_400_000))
    #expect(table.entries.map(\.model) == ["claude-haiku-5-5", "gemini-3.8-flash"] && table.version == "2026.12.27-standard")
    #expect(table.entries[0].extended?.output == Decimal(string: "2.5") && table.entries[1].past?.first?.until == "2027-01-01")
    #expect(table.exchange?.count == 2)
    #expect(throws: (any Error).self) { _ = try PricePackage.open(data, key: Data(repeating: 7, count: 32), now: Date(timeIntervalSince1970: 1_798_400_000)) }
  }
  private static let signature = "99gr5TN/9hx8F3VaejqIPvp/An0vzJT+SVKV3hn2lZeCKKGNhczg7/1DDbcLnsqnqSGMabgz9Imq1vPsmj+NAQ=="
  private static let built = """
    ewoidmVyc2lvbiI6ICIyMDI2LjEyLjI3LXN0YW5kYXJkIiwKInNlcmlhbCI6IDE3OTgzNTEyMDAsCiJlbnRyaWVzIjogWwp7InByb3ZpZGVyIjogImFudGhyb3BpYyIsICJtb2RlbCI6ICJjbGF1ZG
    UtaGFpa3UtNS01IiwgImRpc3BsYXlOYW1lIjogIkNsYXVkZSBIYWlrdSA1LjUiLCAidW5pdCI6ICJVU0QvTVRvayIsICJzb3VyY2UiOiAiaHR0cHM6Ly9wbGF0Zm9ybS5jbGF1ZGUuY29tL2RvY3Mv
    ZW4vYWJvdXQtY2xhdWRlL3ByaWNpbmciLCAidmVyaWZpZWQiOiAiMjAyNi0xMi0yNyIsICJlZmZlY3RpdmUiOiAiMjAyNi0xMC0wNyIsICJjb25kaXRpb25zIjogIlN0YW5kYXJkIHByb2Nlc3Npbm
    ciLCAic3RhbmRhcmQiOiB7ImlucHV0IjogMC4xLCAib3V0cHV0IjogMC41LCAiY2FjaGVkIjogMC4wMSwgInNob3J0V3JpdGUiOiAwLjEyNSwgImxvbmdXcml0ZSI6IDAuMn0sICJ0aHJlc2hvbGQi
    OiAxMDAwMDAsICJleHRlbmRlZCI6IHsiaW5wdXQiOiAwLjUsICJvdXRwdXQiOiAyLjUsICJjYWNoZWQiOiAwLjA1LCAic2hvcnRXcml0ZSI6IDAuNjI1LCAibG9uZ1dyaXRlIjogMX0sICJtb2Rlcy
    I6IHsiYmF0Y2giOiB7ImZhY3RvciI6IDAuNX0sICJ1cyI6IHsiZmFjdG9yIjogMS4xfX0sICJjYWxscyI6IHsid2ViU2VhcmNoIjogMC4wMX19LAp7InByb3ZpZGVyIjogImdvb2dsZSIsICJtb2Rl
    bCI6ICJnZW1pbmktMy44LWZsYXNoIiwgImRpc3BsYXlOYW1lIjogIkdlbWluaSAzLjggRmxhc2giLCAidW5pdCI6ICJVU0QvTVRvayIsICJzb3VyY2UiOiAiaHR0cHM6Ly9haS5nb29nbGUuZGV2L2
    dlbWluaS1hcGkvZG9jcy9wcmljaW5nIiwgInZlcmlmaWVkIjogIjIwMjYtMTItMjciLCAiZWZmZWN0aXZlIjogIjIwMjctMDEtMDEiLCAiY29uZGl0aW9ucyI6ICJTdGFuZGFyZCBwcm9jZXNzaW5n
    LiBPdXRwdXQgaW5jbHVkZXMgdGhpbmtpbmc7IGNhY2hlIHN0b3JhZ2UgaXMgbm90IGNvdW50ZWQiLCAic3RhbmRhcmQiOiB7ImlucHV0IjogMS41LCAib3V0cHV0IjogNy41LCAiY2FjaGVkIjogMC
    4xNSwgInNob3J0V3JpdGUiOiAxLjUsICJsb25nV3JpdGUiOiAxLjV9LCAicGFzdCI6IFt7InVudGlsIjogIjIwMjctMDEtMDEiLCAic3RhbmRhcmQiOiB7ImlucHV0IjogMC43NSwgIm91dHB1dCI6
    IDMuNzUsICJjYWNoZWQiOiAwLjA3NSwgInNob3J0V3JpdGUiOiAwLjc1LCAibG9uZ1dyaXRlIjogMC43NX19XX0KXSwKImV4Y2hhbmdlIjogWwp7ImRhdGUiOiAiMjAyNi0xMi0yNCIsICJiYXNlIj
    ogIkNOWSIsICJzb3VyY2UiOiAiaHR0cHM6Ly93d3cuY2hpbmFtb25leS5jb20uY24vY2hpbmVzZS9jY3Bybm90aWNlY29udGVudC9pbmRleC5odG1sP3NlYXJjaERhdGU9MjAyNi0xMi0yNCIsICJ2
    YWx1ZXMiOiB7IlVTRCI6IDYuNzA0LCAiRVVSIjogNy4xNTgxLCAiSlBZIjogMC4wNDE0NDcsICJIS0QiOiAwLjg1NTQ1LCAiR0JQIjogOC41NTA5LCAiU0dEIjogNS4xNTM0LCAiS1JXIjogMC4wMD
    UwMTY1NTV9fSwKeyJkYXRlIjogIjIwMjYtMTItMjQiLCAiYmFzZSI6ICJUV0QiLCAic291cmNlIjogImh0dHBzOi8vZm9jdXN0YWl3YW4udHcvYnVzaW5lc3MvMjAyNjEyMjQwMDEyIiwgInZhbHVl
    cyI6IHsiVVNEIjogMzMuMDQzfX0KXQp9Cg==
    """

  @Test func onlyAnIntactNewerPackageIsAccepted() throws {
    let signer = Signer(), now = PriceDay.date("2027-02-01")!, serial = Int(now.timeIntervalSince1970)
    func table(_ models: [String], _ serial: Int, exchange: [ExchangeTable]? = nil) -> PriceRegistry {
      PriceRegistry(version: "p", entries: models.map { Self.entry($0, 4, 20, on: "2027-02-01") }, exchange: exchange, serial: serial)
    }
    func open(_ data: Data, _ key: Data? = nil, after earlier: PriceRegistry? = nil) throws -> PriceRegistry {
      try PricePackage.open(data, key: key ?? signer.publicKey, after: earlier, now: now)
    }
    let names = ["claude-a-1", "claude-b-1", "claude-c-1"], good = try signer.package(table(names, serial))
    #expect(try open(good).entries.count == 3)
    // Someone else's signature, a changed table, half a file, no package at all.
    #expect(throws: (any Error).self) { _ = try open(good, Signer().publicKey) }
    var bent = try JSONDecoder().decode(PricePackage.self, from: good)
    bent.payload = Data(String(decoding: bent.payload, as: UTF8.self).replacingOccurrences(of: #""output":20"#, with: #""output":21"#).utf8)
    #expect(bent.payload != (try JSONDecoder().decode(PricePackage.self, from: good)).payload)
    let forged = try JSONEncoder().encode(bent)
    #expect(throws: (any Error).self) { _ = try open(forged) }
    #expect(throws: (any Error).self) { _ = try open(good.prefix(good.count / 2)) }
    #expect(throws: (any Error).self) { _ = try open(Data("{}".utf8)) }
    // An older package sent again, one from the future, one without a number, one that lost its models.
    let known = try open(good), older = try signer.package(table(names, serial - 1))
    #expect(throws: (any Error).self) { _ = try open(older, after: known) }
    let future = try signer.package(table(names, serial + 5 * 86_400))
    #expect(throws: (any Error).self) { _ = try open(future) }
    let nameless = try signer.package(PriceRegistry(version: "p", entries: table(names, serial).entries))
    #expect(throws: (any Error).self) { _ = try open(nameless) }
    let empty = try signer.package(table(["claude-a-1"], serial + 1))
    #expect(throws: (any Error).self) { _ = try open(empty, after: known) }
    // A retired model and the exchange rates of past days stay known.
    func day(_ d: String, _ v: Decimal) -> ExchangeTable { .init(date: d, base: "CNY", source: "https://example.invalid", values: ["USD": v]) }
    let first = try open(try signer.package(table(names, serial, exchange: [day("2027-01-30", 7)])))
    let next = try open(try signer.package(table(["claude-a-1", "claude-b-1"], serial + 1, exchange: [day("2027-01-31", 6)])), after: first)
    #expect(Set(next.entries.map(\.model)) == Set(names) && next.exchange?.map(\.date) == ["2027-01-30", "2027-01-31"])
  }

  /// A model that is only listed as a preview is estimated from that. A preview itself borrows nothing.
  @Test func aPreviewStandsInForItsModel() throws {
    let known = try PriceBook.bundled().price(.antigravity, "gemini-3.1-pro-high")
    #expect(known?.basis == "gemini-3.1-pro-preview" && known?.origin == .estimated && known?.input == 2)
    let day = "2027-01-01"
    let b = PriceBook(bundled: PriceRegistry(version: "t", entries: [
      Self.entry("gemini-3.1-pro", 3, 15, vendor: .google, on: day), Self.entry("gemini-3.1-pro-preview", 2, 12, vendor: .google, on: day),
      Self.entry("gemini-2.5-pro", 1, 10, vendor: .google, on: day), Self.entry("gemini-3.1-flash", 5, 50, vendor: .google, on: day),
    ]))
    #expect(b.price(.gemini, "gemini-3.2-pro")?.basis == "gemini-3.1-pro" && b.price(.gemini, "gemini-3.1-pro-preview")?.origin == .official)
    #expect(b.price(.gemini, "gemini-3.0-pro")?.basis == "gemini-2.5-pro" && b.price(.gemini, "gemini-3.2-flash-preview") == nil)
  }

  // MARK: Exchange rates

  let rates = ExchangeBook([
    ExchangeTable(date: "2027-01-01", base: "CNY", source: "https://example.invalid/1", values: ["USD": 7, "EUR": 8]),
    ExchangeTable(date: "2027-02-01", base: "CNY", source: "https://example.invalid/2", values: ["USD": 6, "EUR": 8]),
    ExchangeTable(date: "2027-02-02", base: "EUR", source: "https://example.invalid/3", values: ["USD": Decimal(string: "0.8")!, "TRY": Decimal(string: "0.02")!]),
  ])

  @Test func ratesOfTheDayApply() {
    func rate(_ currency: String, _ day: String) -> Decimal? { rates.rate(to: currency, on: PriceDay.date(day)!)?.value }
    #expect(rate("CNY", "2027-01-20") == 7 && rate("CNY", "2027-03-01") == 6)
    #expect(rate("CNY", "2026-01-01") == 7)  // nothing older is known
    #expect(rate("TRY", "2027-01-05") == 40 && rate("USD", "2027-01-05") == 1 && rate("KRW", "2027-01-05") == nil)
    // From either table that knows both currencies, the newest first.
    #expect(rate("EUR", "2027-02-01") == Decimal(6) / 8 && rate("EUR", "2027-02-02") == Decimal(string: "0.8"))
    // The user's own rates come first.
    let own = ExchangeRates(baseCurrency: "CNY", rates: ["USD": 9])
    let mine = rates.rate(to: "CNY", on: PriceDay.date("2027-02-05")!, own: own)
    #expect(mine?.value == 9 && mine?.isOwn == true && rates.rate(to: "CNY", on: PriceDay.date("2027-02-05")!)?.isOwn == false)
  }

  @Test func historyIsConvertedDayByDay() throws {
    var s = UsageSnapshot()
    s.exchange = rates
    let calendar = Calendar.current, now = PriceDay.date("2027-02-03")!.addingTimeInterval(43_200)
    for (day, cost) in [("2027-01-31", 10), ("2027-02-02", 100)] {
      var b = UsageBucket(day: calendar.startOfDay(for: PriceDay.date(day)!.addingTimeInterval(43_200)), source: .claude, model: "claude-nova-1")
      (b.requests, b.priced, b.cost) = (1, 1, Decimal(cost))
      s.buckets.append(b)
    }
    let then = try #require(UsageDashboard(s, range: .days30, now: now).converted(to: "CNY"))
    #expect(then.amount == 10 * 7 + 100 * 6 && then.rate.value == 6)
    s.valuation = .current
    #expect(UsageDashboard(s, range: .days30, now: now).converted(to: "CNY")?.amount == Decimal(660))
    #expect(UsageDashboard(s, range: .days30, now: now).converted(to: "KRW") == nil)
  }

  /// A day in a table is the same day for everyone.
  @Test(arguments: ["Asia/Shanghai", "America/New_York", "Pacific/Kiritimati", "Pacific/Pago_Pago"])
  func daysDoNotShiftWithTheTimeZone(_ zone: String) throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: zone))
    func local(_ month: Int, _ day: Int) -> Date { calendar.date(from: DateComponents(year: 2027, month: month, day: day))! }
    var s = UsageSnapshot()
    s.exchange = rates
    for (start, cost) in [(local(1, 31), 10), (local(2, 1), 100)] {
      var b = UsageBucket(day: start, source: .claude, model: "claude-nova-1")
      (b.requests, b.priced, b.cost) = (1, 1, Decimal(cost))
      s.buckets.append(b)
    }
    let then = try #require(UsageDashboard(s, range: .days30, now: local(2, 1).addingTimeInterval(3_600), calendar: calendar).converted(to: "CNY"))
    #expect(then.amount == 10 * 7 + 100 * 6 && then.rate.day == PriceDay.date("2027-02-01"))
    #expect(NXFormat.statedDay("2027-01-01").contains("2027") && NXFormat.statedDay("soon") == "soon")
  }

  /// Amounts are added up exactly and rounded only for display.
  @Test func manySmallAmountsAddUpExactly() throws {
    let b = try PriceBook.bundled()
    var sum = UsageBucket(day: .now, source: .claude, model: "claude-haiku-5-5")
    for _ in 0..<100_000 { sum.add(event("claude-haiku-5-5", on: "2026-12-26", input: 1, output: 1), prices: b) }
    #expect(sum.cost == Decimal(string: "0.06") && sum.estimatedCost == 0)
  }

  // MARK: The updater

  final class MockDownload: PriceDownloading, @unchecked Sendable {
    let lists = LockedValue<[OnlinePrices?]>([]), packages = LockedValue<[Data?]>([]), calls = LockedValue(0)
    func download() async throws -> OnlinePrices {
      calls.withLock { $0 += 1 }
      guard let next = lists.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) else { throw UsageFailure.invalidPrices }
      return next
    }
    func package() async throws -> Data? {
      guard let next = packages.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) else { throw UsageFailure.invalidPrices }
      return next
    }
  }

  @MainActor func finished(_ u: PriceUpdater) async throws {
    for _ in 0..<200 where u.updating { try await Task.sleep(for: .milliseconds(5)) }
    #expect(!u.updating)
  }

  @MainActor @Test func nothingIsFetchedWithoutPermission() async throws {
    let folder = makeTempDirectory(), mock = MockDownload()
    let u = PriceUpdater(directory: folder, downloader: mock)
    u.updateIfDue()
    #expect(!u.automatic && !u.updating && mock.calls.value == 0)
    // Once allowed it goes on by itself, also after a restart.
    mock.lists.withLock { $0 = [Self.list("2027-02-01", Self.entry("claude-nova-1", 4, 20, on: "2027-02-01"))] }
    u.setAutomatic(true)
    try await finished(u)
    #expect(mock.calls.value == 1 && u.error == nil)
    let again = PriceUpdater(directory: folder, downloader: mock)
    again.updateIfDue()
    #expect(again.automatic && !again.updating && mock.calls.value == 1)
    again.updateIfDue(.now.addingTimeInterval(25 * 3_600))
    try await finished(again)
    #expect(mock.calls.value == 2)
  }

  /// Whatever goes wrong, the prices that are already here stay as they are.
  @MainActor @Test func aFailedUpdateLeavesTheOldPrices() async throws {
    let folder = makeTempDirectory(), mock = MockDownload(), signer = Signer()
    let u = PriceUpdater(directory: folder, downloader: mock, key: signer.publicKey)
    var told = 0
    u.changed = { told += 1 }
    let serial = Int(Date.now.timeIntervalSince1970)
    let table = PriceRegistry(version: "p", entries: [Self.entry("claude-nova-1", 4, 20, on: "2027-02-01")], serial: serial)
    mock.lists.withLock { $0 = [Self.list("2027-02-01", Self.entry("claude-nova-1", 4, 20, on: "2027-02-01")), nil, nil] }
    let package = try signer.package(table)
    mock.packages.withLock { $0 = [package, Data("<html>".utf8), nil] }
    u.update()
    try await finished(u)
    let files = [PriceFile.online, PriceFile.official].map { folder.appendingPathComponent($0) }
    let before = try files.map { try Data(contentsOf: $0) }
    #expect(told == 1 && u.error == nil)
    for _ in 0..<2 {
      u.update()
      try await finished(u)
      #expect(try files.map { try Data(contentsOf: $0) } == before && told == 1 && u.error != nil)
    }
    // One source is enough, and it does not touch what the other one brought.
    mock.packages.withLock { $0 = [try! signer.package(PriceRegistry(version: "q", entries: table.entries, serial: serial + 1))] }
    u.update()
    try await finished(u)
    #expect(try Data(contentsOf: files[0]) == before[0] && Data(contentsOf: files[1]) != before[1] && told == 2 && u.error == nil)
  }
}
