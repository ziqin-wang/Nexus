import Foundation
import Testing

@testable import NexusCore

/// Each tool's logs: where they lie, how they are written, and what must be left alone. All logs are
/// synthetic, in the shape the tools' own projects and other readers of them document.
@Suite struct UsageSourceTests {
  /// Writes files below a temporary folder, by their path in it.
  static func folder(_ files: [String: String] = [:]) throws -> URL {
    let root = makeTempDirectory().resolvingSymlinksInPath()
    for (path, text) in files {
      let url = root.appendingPathComponent(path)
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(text.utf8).write(to: url)
    }
    return root
  }
  func names(_ folder: LogFolder) -> [String] {
    folder.list().files.map { $0.path.components(separatedBy: folder.url.lastPathComponent + "/")[1] }.sorted()
  }

  // MARK: Which files are read

  @Test func onlyLogsAreFoundWhereEachToolKeepsThem() throws {
    let cases: [(LocalSource, logs: [String], others: [String])] = [
      (.claude, ["-a/1.jsonl", "-a/1/subagents/agent-2.jsonl"], ["-a/notes.txt", "-a/.hidden/3.jsonl", "-a/.4.jsonl", "settings.json"]),
      (.codex, ["2026/12/01/rollout-1.jsonl", "2026/12/01/rollout-2.jsonl.zst"], ["auth.json", "2026/12/01/state.sqlite", "log.jsonl.bak"]),
      (.cowork, ["user/org/local_1/.claude/projects/-w/1.jsonl"],
       ["user/org/local_1/audit.jsonl", "user/org/local_1/.claude/history.jsonl", "user/org/local_1/.claude/.credentials.json", "user/org/local_1/work/data.jsonl"]),
      (.gemini, ["hash/chats/session-1.jsonl", "hash/chats/session-1.json", "hash/chats/parent/child.jsonl"],
       ["hash/logs.json", "hash/chats/notes.json", "oauth_creds.json", "hash/shell_history"]),
      (.antigravity, ["conv/.system_generated/logs/transcript.jsonl", "conv/.system_generated/logs/transcript_full.jsonl"],
       ["conv/.system_generated/logs/other.jsonl", "conv/task.md", "conv/logs/transcript.jsonl", "conv/.system_generated/steps/transcript.jsonl"]),
    ]
    for c in cases {
      let root = try Self.folder(Dictionary(uniqueKeysWithValues: (c.logs + c.others).map { ($0, "x") }))
      let folder = LogFolder(source: c.0, url: root)
      #expect(names(folder) == c.logs.sorted(), "\(c.0)")
      // A change notification is judged by the same rule.
      for path in c.logs + c.others { #expect((folder.file(at: root.appendingPathComponent(path)) != nil) == c.logs.contains(path), "\(path)") }
    }
  }

  @Test func linksAndForeignFoldersAreLeftAlone() throws {
    let root = try Self.folder(["a.jsonl": "x", "p/b.jsonl": "x"]), outside = try Self.folder(["secret.jsonl": "x", "in/c.jsonl": "x"])
    let fm = FileManager.default
    try fm.createSymbolicLink(at: root.appendingPathComponent("link.jsonl"), withDestinationURL: outside.appendingPathComponent("secret.jsonl"))
    try fm.createSymbolicLink(at: root.appendingPathComponent("linked"), withDestinationURL: outside)
    try fm.linkItem(at: outside.appendingPathComponent("secret.jsonl"), to: root.appendingPathComponent("hard.jsonl"))
    let folder = LogFolder(source: .claude, url: root), list = folder.list()
    #expect(names(folder) == ["a.jsonl", "p/b.jsonl"] && list.skipped == 1)
    for path in ["link.jsonl", "linked/secret.jsonl", "linked/in/c.jsonl", "hard.jsonl", "../\(outside.lastPathComponent)/secret.jsonl"] {
      #expect(folder.file(at: root.appendingPathComponent(path)) == nil, "\(path)")
    }
    #expect(folder.file(at: outside.appendingPathComponent("secret.jsonl")) == nil)
    // The folder itself is a link: whoever set it up may have put it on another disk.
    let door = makeTempDirectory().resolvingSymlinksInPath().appendingPathComponent("door")
    try fm.createSymbolicLink(at: door, withDestinationURL: outside)
    #expect(LogFolder(source: .claude, url: door).list().condition == .refused)
    #expect(LogFolder(source: .claude, url: outside.appendingPathComponent("none")).list().condition == .missing)
    // A file that is exchanged for a link after it was listed is not opened.
    let a = try #require(folder.list().files.first { $0.name == "a.jsonl" })
    try fm.removeItem(at: root.appendingPathComponent("a.jsonl"))
    try fm.createSymbolicLink(at: root.appendingPathComponent("a.jsonl"), withDestinationURL: outside.appendingPathComponent("secret.jsonl"))
    #expect(a.open() == nil)
  }

  /// Folders beyond Claude Code and Codex are not even looked at before the user has agreed.
  @Test func furtherToolsNeedTheirOwnPermission() async throws {
    let claude = try Self.folder(["a.jsonl": claudeLine("msg_01AAAAAAAAAAAAAAAAAAAAAA") + "\n"])
    let gemini = try Self.folder(["h/chats/session-1.jsonl": Self.gemini(["m-1": (100, 0, 10, 0)])])
    let index = UsageIndex(
      directory: makeTempDirectory(), folders: [LogFolder(source: .claude, url: claude), LogFolder(source: .gemini, url: gemini, further: true)])
    var s = try await index.scan()
    #expect(s.buckets.map(\.source) == [.claude] && s.folders.map(\.state) == [.ready, .notAllowed] && s.folders.last?.files == 0)
    s = try await index.update([gemini.appendingPathComponent("h/chats/session-1.jsonl")])
    #expect(s.buckets.map(\.source) == [.claude])
    await index.allowFurther(true)
    s = try await index.scan()
    #expect(Set(s.buckets.map(\.source)) == [.claude, .gemini] && s.folders.map(\.state) == [.ready, .ready])
  }

  // MARK: Compressed Codex logs

  /// 26 lines, 12 requests, 15,108 tokens; made with the reference implementation of Zstandard.
  static let compressed = """
    KLUv/WCyHsUhAJZhXyBgSeswiy1Kjb/kCAmcZNizF0EgfaSVNkX8CJUIwCUHA1gAXABTAMrW+wW+whAgsyTtFejaK5gJoxrKpkQovAIViigD5XpswRiohjJCxkYRVZgyIKos2BbWooYu+S55kMX4UR
    H9ZUGqoQO7G7DIskAvghmRelsRXdyS8R2TyhDLiEY5lzeTtiSUsOCxN/8AykV0iXyP8Dzdg43F5Q2WtggUAreagfzmsJxbi8OSkB3WsqyDw5LtFUV+sWJ8516y5OODS3wGNRgRHZAQclkoolLh5YOK
    5DFTMkBDQ3s48ummm67hk9j7nLTd3YcbTs19jpPaHTGzo+mOUstIOTcvH77t03Vr8yEaJXOsJS8Xo0aDjKup0bDI2GTx2INxPaPGIjnhS8YkJInyBoqlUGM3KvGxRy2jlPqcgxr3wyf5Jl/36TzhCX
    fnPikxe+PIVUo0q1XHfRlN1+xHAvVJqD7JN9Gtjk6HFR9+HMfRvQchdaiE2BFCCTWnt4866wltCoE9qPElUyWiIAVJQaHQHFEFxChEjBHTAxIggYAYiIEkBFGMIURIBMgYYYUQRbQgSYUKHqy/LWMl
    Ct7/wHoma9okFAKW8s2LhNklnf5ZpvOjZYs5fM+ae0JNgQvwuHXaTOUOEJSw9RUIsnrKfgDFLUPxXjhtysPTLMekOVc2/EihM7VJysAR9GY6waiqhFmODnY2rNhh5axvgU+aagSdSba8wKy1L9FLvC
    ozsE97KSoBlUegKYiOuhkt/AozVEixtf5h57LjzMyKpPWqTZb2hSuSTpNl0vI8BpCtGsZDBkv/JYci5bWbRrtW0L9YhhhhatnMV4o6poTEoozFESitUzUM2xapTIbWy9QkIYpUgwDCtM6wjrqwXu0i
    lCE5OJ3ykBdi9/XTBc8MNrZwZLRlQgmp/N1XtvIawhomzqcbtgJZIAzsFhaZnWloMZpIxcw9vIBN1MmGNMpfrkzaEXBK7CPJ433ieFCmma2Aq0iAIAcmiSUzovePFo9EabCSY+i6L+nA0dqBBElgn8
    lJlmArkStc/pbHZgGTrAoWBDEQqZvsRU1pG0nn/wEpPzUyIVzwZLRsTo4E9feqXGClK+PJ1UDIRv/vjpPcna7eLR0mdA8m3QVT17Sufzycqr9Kye2ukeyYc7t06odRBxOCQxF9pPJ3nzwujtSyDZqK
    DAhyYJG4HJdI11JJcKcpz0tdB0CdARWCUwhhRo1JmwOhDYTkxJ4AjKjm0KrRHUYBUiMBghhI1OIFc+BXbSXSnPSWPZSUtiBJVgXqhPgTMD5g4pByhA2N4kiioN+FoDAksO3qHgS0DUjM5Wt0QJedEv
    Bh4lz79tku1D+Tza3tkzWJsiazmSLsKQpGZOMUFhadO88OZKHNjMtszukj6gcx9oNYwP77hmEmqZCoFfzBYusOkP6lTDCZCpGsMs+pAQ==
    """
  /// The same log at the highest level, written in two steps, without its size and with a checksum.
  static let streamed = """
    KLUv/QRoJBIAlhdFHVCLHdi2TfOf6epJoxzlpEbMuBEB/FNPz2gz40jBOwA8AD0ADumjkz/DJrXJNdFVXj60KeTRiN05OGqi/P0Y9CZlS320o+M1UYNSSqAetYWllF3FWWrpo/Hxy37tFRKPJW8Bjp
    EVAX59WmL5+htrCT3KnhrnUlkCR/ko6aPf6IcOMTjNX0Akoo1hR++oLXyKzD3X0DRdtvlKo6NJRDVMgg265J6an97fJgZjUScghjTZR+XPCNtkjt8dAdvD2Qp/ST72sBe980F3TcZORMeH6PDYJb4f
    AX4BUmC+x9pdDOOotdZi9NGJV886axczYJy1LM3uLs134hkCYRvCsmvVDha1lj6068jbcm7Cb6851s+Rl+w0gIKgsalTNiJNkmyNAWBExoZm7i4hJQYZJT3HsCD0JuV8Af7MZrrKCyfrtZGU1Luacp
    fRFV7hs4QuKdByYo/dfU58DqpiUyqFNnEkOcxpSGRkn44Q4kEgNMUz2kTMv+8LLJHNxTTV93wiT7mI1MEaiRip5LxTFg5iRev0gkAjxmVq9lACLAAt/uyQyIQo0NDoy4pdTa3LOACv+ESeIhFkrOBT
    I1JImNS45m8yw9hdpxN/UBobQeSRBkCjR+FXDsQHUAX4GBIpuxOQSjgB67rZAC3jHKBnSRSfjKkB9ESLtRnW2wQQ1x9wlAa72a+FkCiTyedgscvhO0IQ3MqIcoQ7v5AcwHeAiIq0GYwOKCLaEgfbKU
    kgo2MFj3j3dRjnk4UTLosFDfi5AVXBUGWg1O0NAAJKGBLAGw42aJ0R/yfZUiaZkmT2TxZ3z40+Tv0n28Wa5pcv2yJZSkGDtkNV/wywEAuFunoP5nhuOaUciOFPLSjfwZFfBk0QgwQyOhF5zmojEAWi
    q87uNa2q12Ai+cy+eFqryhGArqgwqzrARGQkkODqATIoBCACNgMhBCyEMAQKTkCI8IoiTgALLFg4oFYQK7B/q0RqWe78FB5d+vUiKQtctuU3W2zy9oS2zQxU+4UZU/ep2VbNxdVz7ZYuZSG1iY9yA5
    XDsA5vFxo6EDgNmKcsLTujCB3sI0rqs83qUiYhKeywlSxEs7JGMeVSPVD6myoh0C6T70j5axiaRknt28FvrWBRm1bZlaVWPap2HlG8Vfx4qCERkZqi7QsqRaSfGMSNjP/GDFlkREOBGpmu+fIqpSA9
    lT4aQqojDlg/XPR3gB6OTukoYex2EQWzf38ErhIPFN7LpqVrylUPtCoDBpgjPZGppq1rT3IzZ9vj8O/0KoU6GKgcLSzrzV1v0h1LujIHh/AwiQVB2DCjkUwvJXkbFih8qQFu641Csk6QAWJ0ylqiRl
    lpQlZl4xCPkVzZfxUKYSTGPxXhRi+TdgELzcim
    """
  static func data(_ base64: String) -> Data { Data(base64Encoded: base64, options: .ignoreUnknownCharacters)! }
  static func unpacked(_ data: Data) throws -> Data {
    var out = Data()
    try ZstdDecoder.decode({ data.dropFirst(Int($1)).prefix($0) }) { out.append(contentsOf: $0) }
    return out
  }

  @Test func compressedLogsAreReadAndNotCountedTwice() async throws {
    let plain = try Self.unpacked(Self.data(Self.compressed))
    #expect(digest(plain) == "GG5NPgyKiSBDTFjDBFUQWqw6pYcV+pOd4h/2wTpNVT8=" && plain.count == 8114)
    #expect(try Self.unpacked(Self.data(Self.streamed)) == plain)
    for packed in [Self.compressed, Self.streamed] {
      let root = makeTempDirectory(), folder = makeTempDirectory()
      let log = root.appendingPathComponent("rollout-1.jsonl"), zst = root.appendingPathComponent("rollout-1.jsonl.zst")
      let index = UsageIndex(directory: folder, roots: [.codex: root])
      try plain.write(to: log)
      let before = Tally(try await index.scan())
      #expect(before.requests == 12 && before.tokens == 15_108 && before.priced == 12, "\(before)")
      // Codex puts the compressed log in the place of the plain one, and unpacks it to go on.
      try Self.data(packed).write(to: zst)
      try FileManager.default.removeItem(at: log)
      #expect(Tally(try await index.scan()) == before)
      try plain.write(to: log)
      try FileManager.default.removeItem(at: zst)
      #expect(Tally(try await index.scan()) == before)
      // Found only in its compressed form, and all in one after a rebuild.
      try Self.data(packed).write(to: zst)
      try FileManager.default.removeItem(at: log)
      #expect(Tally(try await UsageIndex(directory: makeTempDirectory(), roots: [.codex: root]).scan()) == before)
      #expect(Tally(try await index.scan(rebuild: true)) == before)
    }
  }

  @Test func aDamagedCompressedLogIsReportedAndHarmless() async throws {
    let root = makeTempDirectory(), good = Self.data(Self.compressed)
    var bent = good
    bent[bent.count / 2] ^= 0xFF
    try bent.write(to: root.appendingPathComponent("a.jsonl.zst"))
    try good.prefix(300).write(to: root.appendingPathComponent("b.jsonl.zst"))
    try Data("no such format".utf8).write(to: root.appendingPathComponent("c.jsonl.zst"))
    try Data((codexLog("other").text).utf8).write(to: root.appendingPathComponent("d.jsonl"))
    let s = try await UsageIndex(directory: makeTempDirectory(), roots: [.codex: root]).scan()
    #expect(s.errors >= 3 && s.files == 4 && s.unreadable == 0)
    #expect(s.buckets.contains { $0.tokens >= 1050 })
  }
  func codexLog(_ id: String) -> Rollout {
    var r = Rollout()
    r.meta(id, at: 0)
    r.turn(at: 1)
    r.use(1000, 0, 50, at: 10)
    return r
  }

  // MARK: Codex

  /// A provider set up by the user is not OpenAI, whatever the model is called.
  @Test func otherProvidersOfCodexAreNotPricedLikeOpenAI() async throws {
    var r = Rollout()
    r.meta("a", at: 0, provider: "my-gateway")
    r.turn(at: 1)
    r.use(1000, 0, 50, at: 10)
    let s = try await UsageIndex(directory: makeTempDirectory(), roots: [.codex: try Self.folder(["a.jsonl": r.text])]).scan()
    #expect(s.buckets.first?.cost == 0 && s.buckets.first?.estimated == 1 && s.prices.first?.seller == .other)
  }

  /// One conversation can use several models and service levels, also half way through.
  @Test func modelAndServiceLevelMayChangeWithinAConversation() async throws {
    var r = Rollout()
    r.meta("a", at: 0)
    r.turn("gpt-6.2-sol", at: 1)
    r.use(100_000, 0, 0, at: 10)
    r.event("event_msg", #"{"type":"thread_settings_applied","thread_settings":{"service_tier":"priority"}}"#, at: 11)
    r.use(100_000, 0, 0, at: 20)
    r.turn("gpt-6-luna", at: 21)
    r.use(100_000, 0, 0, at: 30)
    r.event("event_msg", #"{"type":"thread_settings_applied","thread_settings":{"model":"x"}}"#, at: 31)
    r.use(100_000, 0, 0, at: 40)
    let s = try await UsageIndex(directory: makeTempDirectory(), roots: [.codex: try Self.folder(["a.jsonl": r.text])]).scan()
    let costs = Dictionary(uniqueKeysWithValues: s.buckets.map { ($0.model, $0.cost) })
    #expect(costs == ["gpt-6.2-sol": Decimal(string: "0.6")!, "gpt-6-luna": Decimal(string: "0.03")!], "\(costs)")
  }

  // MARK: Gemini CLI

  /// input, cached, output, thoughts by message id
  static func gemini(_ messages: [String: (Int, Int, Int, Int)], model: String = "gemini-3.1-pro-preview", kind: String = "main") -> String {
    let head = #"{"sessionId":"s-1","projectHash":"h","startTime":"\#(Rollout.stamp(0))","kind":"\#(kind)"}"#
    let lines = messages.sorted { $0.key < $1.key }.enumerated().map { i, m in geminiMessage(m.key, m.value, model, Double(i + 1)) }
    return ([head, #"{"id":"u","timestamp":"\#(Rollout.stamp(0))","type":"user","content":"PRIVATE_TEXT"}"#] + lines).joined(separator: "\n") + "\n"
  }
  static func geminiMessage(_ id: String, _ t: (Int, Int, Int, Int), _ model: String, _ at: Double) -> String {
    #"{"id":"\#(id)","timestamp":"\#(Rollout.stamp(at))","type":"gemini","content":"PRIVATE_TEXT","tokens":{"input":\#(t.0),"output":\#(t.2),"cached":\#(t.1),"thoughts":\#(t.3),"tool":0,"total":\#(t.0 + t.2 + t.3)},"model":"\#(model)"}"#
  }

  @Test func geminiThinkingIsOutputAndCachedInputIsPartOfTheInput() async throws {
    let text = Self.gemini(["6f1c2b8e-0000-4000-8000-000000000001": (100_000, 40_000, 1_000, 3_000)])
    let root = try Self.folder(["h/chats/session-1.jsonl": text])
    let folder = makeTempDirectory()
    let index = UsageIndex(directory: folder, roots: [.gemini: root]), s = try await index.scan()
    let b = try #require(s.buckets.first)
    #expect(b.tokens == 104_000 && b.fresh == 60_000 && b.cached == 40_000 && b.output == 4_000 && b.reasoning == 3_000 && b.origin == .cli)
    // 60,000 × $2 + 40,000 × $0.20 + 4,000 × $12, per million
    #expect(b.cost == Decimal(string: "0.176") && b.estimated == 0)
    let stored = try Data(contentsOf: folder.appendingPathComponent("usage.sqlite"))
    #expect(stored.range(of: Data("PRIVATE_TEXT".utf8)) == nil && stored.range(of: Data(root.path.utf8)) == nil)
  }

  /// Older versions keep one document per conversation and write it anew with every message; an update
  /// turns it into lines. Neither may count anything again.
  @Test func geminiDocumentsAreWrittenAgainAndAgain() async throws {
    func document(_ n: Int) -> String {
      let all = (1...n).map { Self.geminiMessage("6f1c2b8e-0000-4000-8000-00000000000\($0)", (1000 * $0, 0, 10, 0), "gemini-2.5-pro", Double($0)) }
      return #"{"sessionId":"s-1","projectHash":"h","messages":["# + all.joined(separator: ",") + "]}"
    }
    let root = try Self.folder(["h/chats/session-1.json": document(1)]), url = root.appendingPathComponent("h/chats/session-1.json")
    let index = UsageIndex(directory: makeTempDirectory(), roots: [.gemini: root])
    #expect(Tally(try await index.scan()).tokens == 1010)
    try Data(document(3).utf8).write(to: url, options: .atomic)
    #expect(Tally(try await index.update([url])).tokens == 6030)
    // Half written: the last good state stays, and the next version is read again.
    try Data(document(4).utf8.prefix(300)).write(to: url)
    let half = try await index.update([url])
    #expect(Tally(half).tokens == 6030 && half.errors == 1)
    try FileManager.default.removeItem(at: url)
    let lines = document(4).replacingOccurrences(of: #""messages":["#, with: #""x":1}"# + "\n").replacingOccurrences(of: "},{", with: "}\n{").dropLast(2) + "\n"
    try Data(lines.utf8).write(to: root.appendingPathComponent("h/chats/session-1.jsonl"))
    let t = Tally(try await index.scan())
    #expect(t.requests == 4 && t.tokens == 10_040, "\(t)")
  }

  @Test func geminiAgentsAreTheirOwnOrigin() async throws {
    let root = try Self.folder([
      "h/chats/session-1.jsonl": Self.gemini(["1": (100, 0, 10, 0)]),
      "h/chats/parent/child.jsonl": Self.gemini(["1": (100, 0, 10, 0)], kind: "subagent").replacingOccurrences(of: "s-1", with: "s-2"),
    ])
    let s = try await UsageIndex(directory: makeTempDirectory(), roots: [.gemini: root]).scan()
    #expect(s.buckets.map(\.requests).reduce(0, +) == 2 && Set(s.buckets.map(\.origin)) == [.cli, .agent])
  }

  // MARK: Antigravity

  /// The same step stands in two files. Its cached input is counted beside the input, and the model name
  /// carries the thinking level.
  @Test func antigravityStepsAreCountedOnce() async throws {
    func step(_ n: Int, _ model: String?) -> String {
      let name = model.map { #","model":"\#($0)""# } ?? ""
      return #"{"step_index":\#(n),"type":"PLANNER_RESPONSE","created_at":"\#(Rollout.stamp(Double(n)))","content":"PRIVATE_TEXT","input_tokens":1000,"cache_read_tokens":9000,"output_tokens":100\#(name)}"#
    }
    let text = [#"{"step_index":0,"type":"USER_INPUT","created_at":"\#(Rollout.stamp(0))"}"#, step(1, "gemini-3.1-pro-preview-high"), step(2, nil)].joined(separator: "\n") + "\n"
    let place = "conv-1/.system_generated/logs/"
    let root = try Self.folder([
      place + "transcript.jsonl": text, place + "transcript_full.jsonl": text, "conv-2/.system_generated/logs/transcript.jsonl": text,
    ])
    let s = try await UsageIndex(directory: makeTempDirectory(), roots: [.antigravity: root]).scan()
    let t = Tally(s)
    #expect(t.requests == 4 && t.tokens == 4 * 10_100 && t.doubtful == 0, "\(t)")
    // 1,000 × $2 + 9,000 × $0.20 + 100 × $12, twice; the steps without a model have no price.
    #expect(t.priced == 2 && t.cost == Decimal(string: "0.01"), "\(t)")
  }

  // MARK: Claude

  /// The desktop app's local tasks write the format of Claude Code. A response found in both places is one.
  @Test func aResponseInTwoPlacesIsOne() async throws {
    let line = claudeLine("msg_01AAAAAAAAAAAAAAAAAAAAAA", request: "req_1") + "\n"
    let code = try Self.folder(["-p/1.jsonl": line]), desktop = try Self.folder(["u/o/l/.claude/projects/-w/1.jsonl": line])
    var found = [LocalSource]()
    for order in [[LocalSource.claude, .cowork], [.cowork, .claude]] {
      let folders = order.map { LogFolder(source: $0, url: $0 == .claude ? code : desktop) }
      let s = try await UsageIndex(directory: makeTempDirectory(), folders: folders).scan()
      #expect(Tally(s).requests == 1)
      found += s.buckets.map(\.source)
    }
    #expect(found.count == 2 && found[0] == found[1])
  }

  /// Fast mode, web searches and a price for the United States all stand in the usage of a response.
  @Test func claudeServiceLevelsAreRead() async throws {
    func cost(_ extra: String, model: String = "claude-opus-5-6") async throws -> (Decimal, estimated: Int) {
      let text = claudeLine("msg_01AAAAAAAAAAAAAAAAAAAAAA", model: model, input: 1_000_000, output: 0, extra: extra) + "\n"
      let s = try await UsageIndex(directory: makeTempDirectory(), roots: [.claude: try Self.folder(["a.jsonl": text])]).scan()
      let b = try #require(s.buckets.first)
      return (b.cost + b.estimatedCost, b.estimated)
    }
    #expect(try await cost(#","service_tier":"standard","speed":"standard","inference_geo":"global""#) == (4, 0))
    #expect(try await cost(#","speed":"fast""#) == (8, 0))
    #expect(try await cost(#","service_tier":"batch""#) == (2, 0))
    #expect(try await cost(#","inference_geo":"us","server_tool_use":{"web_search_requests":2,"web_fetch_requests":5}"#) == (Decimal(string: "4.42")!, 0))
    #expect(try await cost(#","service_tier":"priority""#).estimated == 1)
  }

  /// A request declined before any output is free, unless it was declined for one of three reasons.
  @Test func declinedRequestsCostWhatTheyCost() async throws {
    for (category, output, cost) in [("cyber", 0, 0), ("bio", 0, 4), ("cyber", 1_000_000, 24)] {
      let stop = #""stop_reason":"refusal","stop_details":{"type":"refusal","category":"\#(category)"},"#
      let text = claudeLine("msg_01AAAAAAAAAAAAAAAAAAAAAA", model: "claude-opus-5-6", input: 1_000_000, output: output, message: stop) + "\n"
      let t = Tally(try await UsageIndex(directory: makeTempDirectory(), roots: [.claude: try Self.folder(["a.jsonl": text])]).scan())
      #expect(t.cost == Decimal(cost) && t.priced == 1, "\(category) \(output)")
    }
  }

  /// Fields that vanish, appear or change their type: the line is reported or read, never guessed.
  @Test func unknownShapesDoNotStopTheRest() async throws {
    let good = claudeLine("msg_01AAAAAAAAAAAAAAAAAAAAAA", extra: #","new_field":{"a":[1,2]}"#)
    let lines = [
      good.replacingOccurrences(of: "msg_01A", with: "msg_01B").replacingOccurrences(of: #""input_tokens":10"#, with: #""input_tokens":"10""#),
      good.replacingOccurrences(of: "msg_01A", with: "msg_01C").replacingOccurrences(of: #""output_tokens":5"#, with: #""output_tokens":-5"#),
      good.replacingOccurrences(of: "msg_01A", with: "msg_01D").replacingOccurrences(of: #""input_tokens":10"#, with: #""input_tokens":1.5e30"#),
      good.replacingOccurrences(of: "msg_01A", with: "msg_01E").replacingOccurrences(of: #""timestamp":"2026"#, with: #""timestamp":"in 2026"#),
      #"{"type":"assistant","message":{"usage":7}}"#, #"["usage"]"#, #"{"usage":"#, good,
    ]
    let s = try await UsageIndex(directory: makeTempDirectory(), roots: [.claude: try Self.folder(["a.jsonl": lines.joined(separator: "\n") + "\n"])]).scan()
    let t = Tally(s)
    #expect(t.requests == 1 && t.tokens == 15 && s.errors == 6, "\(t) \(s.errors)")
  }
}
