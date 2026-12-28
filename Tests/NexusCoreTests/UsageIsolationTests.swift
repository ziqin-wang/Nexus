import Foundation
import Testing

@testable import NexusCore

/// Checks the source text itself: the usage core has no way to a network, to credentials or to other
/// programs, and the part that downloads prices has none to usage data. A new file that joins either
/// side is covered by its name; a word that must not be there fails the test, not a review.
@Suite struct UsageIsolationTests {
  static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  /// File name to source text without comments.
  static func sources(_ folder: String) throws -> [String: String] {
    let base = root.appendingPathComponent("Sources/" + folder)
    var out = [String: String]()
    let files = try #require(FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil))
    for case let url as URL in files where url.pathExtension == "swift" {
      let text = try String(contentsOf: url, encoding: .utf8)
      out[url.lastPathComponent] = text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
    }
    return out
  }
  static func has(_ text: String, _ word: String) -> Bool {
    text.range(of: "(?<![A-Za-z0-9_])" + NSRegularExpression.escapedPattern(for: word), options: .regularExpression) != nil
  }

  /// Everything that finds, reads, stores, prices and adds up usage.
  static let core = ["Usage", "LocalUsage", "Zstd", "ModelIdentity", "ExchangeBook", "PriceBook", "PriceRegistry", "PricePackage", "PriceFeed", "SQLite", "ClaudeUsage", "CodexUsage", "GeminiUsage"]
  static let updater = ["PriceUpdater.swift", "PriceDownload.swift"]

  static func usageFiles() throws -> [String: String] {
    try sources("NexusCore").filter { name, _ in core.contains { name.hasPrefix($0) } && !updater.contains(name) }
  }

  @Test func theUsageCoreCannotReachANetwork() throws {
    let files = try Self.usageFiles()
    #expect(files.count >= 17, "\(files.keys.sorted())")
    let forbidden = [
      "URLSession", "URLRequest", "URLConnection", "URLProtocol", "CFNetwork", "CFSocket", "CFStream", "CFHTTP", "NWConnection", "NWPath", "NWListener", "Network", "SystemConfiguration",
      "WebKit", "WKWebView", "socket(", "connect(", "getaddrinfo", "gethostbyname", "send(", "sendto(", "InputStream", "OutputStream", "NetService", "Bonjour", "MultipeerConnectivity",
      "Process(", "posix_spawn", "popen(", "system(", "execv", "fork(", "NSWorkspace", "NSAppleScript", "XPCConnection", "NSXPC", "dlopen", "dlsym", "DistributedNotificationCenter",
      "SecItem", "Keychain", "SecretStore", "getenv", "environment", "UserDefaults", "Pasteboard", "contentsOf: address",
    ]
    for (name, text) in files {
      for word in forbidden where Self.has(text, word) { Issue.record("\(name) mentions \(word)") }
      let imports = text.components(separatedBy: "\n").filter { $0.hasPrefix("import ") }.map { $0.dropFirst(7).trimmingCharacters(in: .whitespaces) }
      #expect(Set(imports).isSubset(of: ["Foundation", "Darwin", "CoreServices", "CryptoKit", "SQLite3", "Observation"]), "\(name): \(imports)")
    }
  }

  /// The addresses of the price lists stand in one place, and nothing is added to them.
  @Test func onlyThePriceDownloadUsesTheNetworkHere() throws {
    let all = try Self.sources("NexusCore")
    let download = try #require(all["PriceDownload.swift"]), updater = try #require(all["PriceUpdater.swift"])
    #expect(Self.has(download, "URLSession") && !Self.has(updater, "URLSession"))
    let addresses = download.matches(of: /"(https:[^"]+)"/).map { String($0.1) }
    #expect(addresses == ["https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json", "https://models.dev/api.json"])
    // No parameters, no body, no way for a model name or anything else from this Mac to get in.
    for word in ["httpBody", "httpMethod", "URLQueryItem", "URLComponents", "setValue", "upload", "Bundle", "ProcessInfo", "Host", "UUID", "?\\("] {
      #expect(!Self.has(download, word), "\(word)")
    }
  }

  @Test func theUpdaterCannotReachUsageData() throws {
    let all = try Self.sources("NexusCore")
    for name in Self.updater {
      let text = try #require(all[name])
      for word in [
        "UsageIndex", "UsageLedger", "UsageSnapshot", "UsageEvent", "UsageBucket", "LocalUsageStore", "LocalSource", "LogFolder", "SQLite", "usage.sqlite", "homeDirectory", "FileManager.default.urls",
        "DataDirectory", "enumerator", "contentsOfDirectory", "prices-custom", "PriceFile.custom", "PriceFile.imported", "PriceFile.valuation",
      ] { #expect(!Self.has(text, word), "\(name) mentions \(word)") }
    }
  }

  /// Every page shows the sums of `UsageDashboard`. A view that added usage up by itself could come to
  /// another figure than the one beside it.
  @Test func viewsAddNothingUpThemselves() throws {
    let views = try Self.sources("NexusApp")
    #expect(views.values.contains { $0.contains("UsageDashboard(") })
    for (name, text) in views {
      for word in [".buckets", "snapshot.hourly", "UsageBucket", "UsageIndex", "UsageLedger", "UsageSummary"] where text.contains(word) {
        Issue.record("\(name) reads \(word)")
      }
    }
  }

  /// `ViewThatFits` builds its content anew at every measurement. A system control in there asks for one
  /// layout pass after the other, until macOS ends the app. A row with controls folds by the width of its page instead.
  @Test func noSystemControlIsBuiltAnewWhileMeasuring() throws {
    var seen = 0
    for (name, text) in try Self.sources("NexusApp") {
      for part in text.components(separatedBy: "ViewThatFits").dropFirst() {
        var depth = 0
        let body = part.drop { $0 != "{" }.prefix {
          depth += $0 == "{" ? 1 : $0 == "}" ? -1 : 0
          return depth > 0
        }
        seen += 1
        #expect(!body.contains(/[Pp]icker|Toggle|TextField|SecureField|TextEditor|Stepper|Slider|Menu\b/), "\(name): \(body)")
      }
    }
    #expect(seen >= 5)
  }

  /// Nothing from outside is linked in: no analytics, no package at all.
  @Test func thereAreNoDependencies() throws {
    let manifest = try String(contentsOf: Self.root.appendingPathComponent("Package.swift"), encoding: .utf8)
    #expect(!manifest.contains(".package("))
  }

  /// The two sides meet only in the container, and there in folders of their own.
  @MainActor @Test func pricesHaveAFolderOfTheirOwn() async throws {
    let root = makeTempDirectory()
    let container = AppContainer(
      directory: DataDirectory(root: root), secrets: InMemorySecretStore(), localProvider: SimulatedLocalMetrics(), inMemoryHistory: true, isolated: true)
    #expect(!container.prices.automatic && !container.usage.enabled)
    let samples = PriceHistoryTests.MockDownload()
    samples.lists.withLock { $0 = [PriceHistoryTests.list("2027-01-05", PriceHistoryTests.entry("claude-saga-1", 10, 100, on: "2027-01-05"))] }
    let folder = root.appendingPathComponent("Prices"), updater = PriceUpdater(directory: folder, downloader: samples)
    updater.update()
    for _ in 0..<200 where updater.updating { try await Task.sleep(for: .milliseconds(5)) }
    #expect(try Set(FileManager.default.contentsOfDirectory(atPath: folder.path)) == [PriceFile.online, PriceFile.updates])
  }
}
