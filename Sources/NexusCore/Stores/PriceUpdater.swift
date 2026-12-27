import Foundation
import Observation

/// Keeps the public price list up to date once the user has allowed it. Knows nothing about usage: it
/// has a folder of its own, fetches whole lists on a fixed rhythm and only says that they changed.
@MainActor @Observable public final class PriceUpdater {
  /// Off until the user turns it on.
  public private(set) var automatic: Bool
  public private(set) var updating = false
  public private(set) var error: String?
  @ObservationIgnored var changed: @MainActor () -> Void = {}
  @ObservationIgnored private var schedule: PriceSchedule
  private let files: JSONFileStore
  private let downloader: PriceDownloading
  /// Whose signature a price package needs.
  private let key: Data?

  init(directory: URL, downloader: PriceDownloading, key: Data? = PricePackage.channel?.key) {
    files = JSONFileStore(directory: directory)
    self.downloader = downloader
    self.key = key
    schedule = (try? files.load(PriceSchedule.self, PriceFile.updates)).flatMap { $0 } ?? PriceSchedule()
    automatic = schedule.automatic
  }

  public func setAutomatic(_ on: Bool) {
    schedule.automatic = on
    automatic = on
    save()
    if on { update() }
  }

  func updateIfDue(_ now: Date = .now) {
    if schedule.isDue(now) { update() }
  }

  /// Fetches everything now. What is already here stays in use until the new prices have been checked.
  public func update() {
    guard !updating else { return }
    updating = true
    error = nil
    schedule.attempt = .now
    save()
    Task {
      // Two independent sources: one that fails does not hold up the other.
      async let lists = downloader.download()
      async let package = downloader.package()
      var arrived = false
      do {
        let earlier = (try? files.load(OnlinePrices.self, PriceFile.online)).flatMap { $0 }
        // Written in one step: a crash leaves the old list.
        try files.write(try files.encode(try await lists.continuing(earlier)), PriceFile.online)
        arrived = true
      } catch {}
      do {
        if let key, let data = try await package {
          let earlier = (try? Data(contentsOf: files.url(PriceFile.official))).flatMap { try? PriceRegistry.decode($0) }
          try files.write(try JSONEncoder().encode(try PricePackage.open(data, key: key, after: earlier)), PriceFile.official)
          arrived = true
        }
      } catch {}
      if arrived {
        schedule.failures = 0
        changed()
      } else {
        schedule.failures = (schedule.failures ?? 0) + 1
        error = L("Could not download the price list. The prices already here stay in use.")
      }
      save()
      updating = false
    }
  }

  private func save() {
    if let data = try? files.encode(schedule) { try? files.write(data, PriceFile.updates) }
  }
}

/// When to fetch prices: once a day, later and later after failures. Nothing about usage plays a part,
/// so the time of a request tells nobody that a new model was used.
struct PriceSchedule: Codable, Sendable {
  var automatic = false
  var attempt: Date?
  /// Failures in a row.
  var failures: Int?

  func isDue(_ now: Date) -> Bool {
    guard automatic else { return false }
    guard let attempt, attempt <= now else { return true }
    let wait = failures.map { $0 > 0 ? min(24, pow(2, Double($0 - 1))) : 24 } ?? 24
    return now.timeIntervalSince(attempt) >= wait * 3_600
  }
}
