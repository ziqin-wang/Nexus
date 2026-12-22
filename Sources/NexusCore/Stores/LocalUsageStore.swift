import Foundation
import Observation

@MainActor @Observable public final class LocalUsageStore {
  public private(set) var snapshot = UsageSnapshot()
  public private(set) var enabled: Bool
  public private(set) var busy = false
  public private(set) var watching = false
  private(set) var lastCatchUp = Date.distantPast
  public private(set) var error: String?
  private let files: JSONFileStore
  private let index: UsageIndex
  @ObservationIgnored private var task: Task<Void, Never>?
  @ObservationIgnored private var watcher: UsageWatcher?
  @ObservationIgnored private var fallback: Task<Void, Never>?
  /// Files polled between directory events; files the directory stream reports join it at once.
  @ObservationIgnored private(set) var recentFiles: RecentUsageFiles?
  @ObservationIgnored var background = false
  @ObservationIgnored private var debounce: Task<Void, Never>?
  @ObservationIgnored private var pending = Set<URL>()
  @ObservationIgnored private var needsFull = false
  /// Prices changed: the next pass prices everything again without reading any log.
  @ObservationIgnored private var needsPricing = false
  @ObservationIgnored private var generation = 0

  /// Whether the public price list is downloaded when it is due. Off until the user turns it on.
  public private(set) var updatesPrices = false
  public private(set) var updatingPrices = false
  public private(set) var priceError: String?
  @ObservationIgnored private let downloader: PriceDownloading?
  @ObservationIgnored private var priceSchedule = PriceSchedule()

  init(directory: URL, index: UsageIndex? = nil, prices downloader: PriceDownloading? = nil) {
    files = JSONFileStore(directory: directory)
    self.index = index ?? UsageIndex(directory: directory)
    self.downloader = downloader
    enabled = (try? files.load(Bool.self, "enabled.json")) == true
    priceSchedule = (try? files.load(PriceSchedule.self, PriceFile.updates)).flatMap { $0 } ?? PriceSchedule()
    updatesPrices = priceSchedule.automatic
  }
  public func authorize(_ allow: Bool) {
    do {
      try files.write(try files.encode(allow), "enabled.json")
      enabled = allow
      if allow { refresh() } else { stop() }
    } catch { self.error = L("Could not save permissions") }
  }
  public func cancel() { task?.cancel() }
  public func stop() {
    generation += 1
    fallback?.cancel()
    fallback = nil
    recentFiles = nil
    watcher = nil
    watching = false
    debounce?.cancel()
    debounce = nil
    pending.removeAll()
    needsFull = false
    cancel()
  }
  private func listen() {
    guard watcher == nil else { return }
    let token = generation
    let recent = recentFiles ?? RecentUsageFiles(roots: Array(index.roots.values))
    recentFiles = recent
    if fallback == nil {
      fallback = Task { [weak self] in
        while !Task.isCancelled {
          let urls = await recent.changes()
          if !urls.isEmpty && !Task.isCancelled {
            self?.pending.formUnion(urls)
            self?.schedule()
          }
          guard self != nil, await Task.pause(seconds: self?.background == true ? 5 : 2) else {
            return
          }
        }
      }
    }
    watcher = UsageWatcher(roots: Array(index.roots.values)) { [weak self] files in
      Task { @MainActor in
        guard let self, self.enabled, self.generation == token else { return }
        if let files { Task { await recent.track(files) } }
        if let files, !self.needsFull {
          self.pending.formUnion(files)
          if self.pending.count > 256 {
            self.needsFull = true
            self.pending.removeAll()
          }
        } else {
          self.needsFull = true
        }
        self.schedule()
      }
    }
    watching = watcher != nil
  }
  private func schedule() {
    guard enabled, fallback != nil, debounce == nil, task == nil, needsFull || needsPricing || !pending.isEmpty
    else { return }
    debounce = Task { [weak self] in
      guard await Task.pause(seconds: 0.45), let self else { return }
      self.debounce = nil
      guard self.task == nil, self.enabled, self.fallback != nil else { return }
      let changes = self.needsFull ? nil : self.pending
      self.pending.removeAll()
      self.needsFull = false
      self.needsPricing = false
      self.run(changes: changes)
    }
  }
  public func refresh(rebuild: Bool = false, priceFile: URL? = nil) {
    guard enabled && task == nil && !busy else { return }
    if snapshot.unreadable > 0 { watcher = nil }
    listen()
    run(rebuild: rebuild, priceFile: priceFile, changes: nil)
  }
  private func run(rebuild: Bool = false, priceFile: URL? = nil, changes: Set<URL>?) {
    busy = true
    error = nil
    task = Task {
      defer {
        busy = false
        task = nil
        schedule()
      }
      do {
        let result: UsageSnapshot
        if let changes {
          result = try await index.update(changes)
        } else {
          result = try await index.scan(rebuild: rebuild, priceFile: priceFile)
        }
        try Task.checkCancellation()
        if changes == nil { lastCatchUp = .now }
        snapshot = result
        updatePricesIfDue()
      } catch is CancellationError { self.error = L("Cancelled") } catch UsageFailure.invalidPrices
      { self.error = L("Invalid price file") } catch {
        self.error = L("Indexing or import failed. Check format, permissions and free space.")
      }
    }
  }
  // MARK: Prices

  public func setUpdatesPrices(_ on: Bool) {
    priceSchedule.automatic = on
    updatesPrices = on
    savePriceSchedule()
    if on { updatePrices() }
  }

  /// Downloads the public price list now and prices everything again.
  public func updatePrices() {
    guard let downloader, !updatingPrices else { return }
    updatingPrices = true
    priceError = nil
    priceSchedule.attempted(for: snapshot.modelsWithoutPrice.map(\.id), at: .now)
    savePriceSchedule()
    Task {
      defer { updatingPrices = false }
      do {
        try files.write(try files.encode(try await downloader.download()), PriceFile.online)
        reprice()
      } catch { priceError = L("Could not download the price list. The prices already here stay in use.") }
    }
  }

  private func updatePricesIfDue() {
    guard updatesPrices, downloader != nil,
      priceSchedule.isDue(missing: snapshot.modelsWithoutPrice.map(\.id), updated: snapshot.pricesUpdated, now: .now)
    else { return }
    updatePrices()
  }

  private func savePriceSchedule() {
    if let data = try? files.encode(priceSchedule) { try? files.write(data, PriceFile.updates) }
  }

  /// The user's own price for a model; nil goes back to the known one.
  public func setPrice(_ price: CustomPrice?, source: LocalSource, model: String) {
    var own = (try? files.load([CustomPrice].self, PriceFile.custom)).flatMap { $0 } ?? []
    own.removeAll { $0.source == source && $0.model == model }
    if let price, price.valid { own.append(price) }
    do {
      try files.write(try files.encode(own), PriceFile.custom)
      reprice()
    } catch { priceError = L("Could not save the price") }
  }

  public func removeImportedPrices() {
    files.remove(PriceFile.imported)
    reprice()
  }

  private func reprice() {
    needsPricing = true
    schedule()
  }

  public func erase() async {
    guard !busy else { return }
    authorize(false)
    guard !enabled else { return }
    await task?.value
    busy = true
    defer { busy = false }
    do {
      try await index.clear()
      snapshot = UsageSnapshot()
      error = nil
    } catch { self.error = L("Could not delete the index") }
  }
}

/// When to look for new prices: once a day, at once for a model never seen before, and every six
/// hours while a model still has no price of its own.
struct PriceSchedule: Codable, Sendable {
  var automatic = false
  var attempt: Date?
  /// Models already looked for, so an unlisted one does not cause a download every few minutes.
  var asked: Set<String> = []

  mutating func attempted(for models: [String], at now: Date) {
    attempt = now
    asked = Set(models)
  }

  func isDue(missing: [String], updated: Date?, now: Date) -> Bool {
    let since = attempt.map { now.timeIntervalSince($0) } ?? .infinity
    if !Set(missing).isSubset(of: asked) { return since >= 600 }
    if !missing.isEmpty { return since >= 6 * 3_600 }
    return since >= 3_600 && (updated.map { now.timeIntervalSince($0) } ?? .infinity) >= 24 * 3_600
  }
}
