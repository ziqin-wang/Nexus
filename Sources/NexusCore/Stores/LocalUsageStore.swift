import Foundation
import Observation

/// What the interface knows about local AI usage. Three things run on their own: showing the stored
/// history, collecting new usage (only with permission), and pricing. Stopping one leaves the others.
@MainActor @Observable public final class LocalUsageStore {
  public private(set) var snapshot = UsageSnapshot()
  /// Whether new usage may be collected. The stored history is shown either way.
  public private(set) var enabled: Bool
  /// Whether the folders of further tools may be read as well.
  public private(set) var readsFurther: Bool
  /// A pass the user waits for is running. Small updates in between do not count.
  public private(set) var busy = false
  public private(set) var watching = false
  /// When logs were last looked at.
  public private(set) var scanned: Date?
  public private(set) var error: String?
  private(set) var lastCatchUp = Date.distantPast
  /// Every place there is to read, for asking before anything is looked at.
  public let places: [UsageFolder]
  /// There is something to show, or soon will be. Does not depend on collection being on.
  public var hasStatistics: Bool { enabled || !snapshot.buckets.isEmpty }

  private let files: JSONFileStore
  private let index: UsageIndex
  /// The module is on.
  @ObservationIgnored private var active = false
  @ObservationIgnored private var asleep = false
  @ObservationIgnored var background = false

  @ObservationIgnored private var task: Task<Void, Never>?
  @ObservationIgnored private var watcher: UsageWatcher?
  @ObservationIgnored private var watched = Set<LogFolder>()
  @ObservationIgnored private var poll: Task<Void, Never>?
  @ObservationIgnored private var debounce: Task<Void, Never>?
  /// Files polled between directory events; files the directory stream reports join it at once.
  @ObservationIgnored private(set) var recentFiles: RecentUsageFiles?
  @ObservationIgnored private var generation = 0

  // What the next pass has to do.
  @ObservationIgnored private var pending = Set<URL>()
  @ObservationIgnored private var needsFull = false
  @ObservationIgnored private var needsRebuild = false
  /// The history has to be shown again, at first or because prices changed. Reads no log.
  @ObservationIgnored private var needsHistory = false
  /// The user waits for the next pass.
  @ObservationIgnored private var visibly = false

  init(directory: URL, index: UsageIndex? = nil) {
    files = JSONFileStore(directory: directory)
    let index = index ?? UsageIndex(directory: directory)
    self.index = index
    places = index.folders.map { UsageFolder(source: $0.source, place: $0.place, further: $0.further, state: .notAllowed) }
    enabled = (try? files.load(Bool.self, "enabled.json")) == true
    readsFurther = (try? files.load(Bool.self, "further.json")) == true
  }

  // MARK: Permission

  public func authorize(_ allow: Bool, further: Bool? = nil) {
    do {
      if let further {
        try files.write(try files.encode(further), "further.json")
        readsFurther = further
      }
      try files.write(try files.encode(allow), "enabled.json")
      enabled = allow
      stopCollecting()
      refresh()
    } catch { self.error = L("Could not save permissions") }
  }

  // MARK: Running

  /// Shows the history and, with permission, reads everything new and keeps watching.
  public func refresh(rebuild: Bool = false) {
    active = true
    visibly = true
    catchUp()
    if rebuild && enabled { needsRebuild = true }
    next()
  }

  /// The same without showing it: once in a while, and after sleep.
  func catchUp() {
    guard active, !asleep else { return }
    if enabled {
      listen()
      needsFull = true
    } else {
      needsHistory = true
    }
    next()
  }

  /// Turns the module off.
  public func stop() {
    active = false
    stopCollecting()
  }

  public func cancel() { task?.cancel() }

  func sleep() { asleep = true }
  func wake() {
    asleep = false
    if active && enabled { catchUp() }
  }

  /// Prices or rates changed: everything is priced again, without reading any log.
  func reprice() {
    needsHistory = true
    next()
  }

  private func stopCollecting() {
    generation += 1
    poll?.cancel()
    debounce?.cancel()
    (poll, debounce, recentFiles, watcher) = (nil, nil, nil, nil)
    (watched, pending, needsFull, needsRebuild) = ([], [], false, false)
    watching = false
    cancel()
  }

  private func listen() {
    let folders = index.folders.filter { readsFurther || !$0.further }
    let token = generation
    let recent = recentFiles ?? RecentUsageFiles(folders: folders)
    recentFiles = recent
    if poll == nil {
      poll = Task { [weak self] in
        while !Task.isCancelled {
          if self?.asleep == false {
            let urls = await recent.changes()
            if Task.isCancelled { return }
            if !urls.isEmpty { self?.changed(urls) }
            // A tool was installed or used for the first time.
            if let self, await recent.present() != self.watched { self.watch(folders, token) }
          }
          guard let self, await Task.pause(seconds: await recent.pause(background: self.background)) else { return }
        }
      }
    }
    watch(folders, token)
  }

  private func watch(_ folders: [LogFolder], _ token: Int) {
    let ready = Set(folders.filter(\.isReady))
    guard token == generation, ready != watched || watcher == nil else { return }
    watched = ready
    watcher = UsageWatcher(folders: Array(ready)) { [weak self] files in
      Task { @MainActor in
        guard let self, self.enabled, self.generation == token else { return }
        if let files, let recent = self.recentFiles { Task { await recent.track(files) } }
        self.changed(files)
      }
    }
    if watching != (watcher != nil) { watching.toggle() }
  }

  /// Nil: too much at once to tell, look at everything.
  private func changed(_ files: Set<URL>?) {
    pending.formUnion(files ?? [])
    if files == nil || pending.count > 256 {
      needsFull = true
      pending = []
    }
    guard debounce == nil, task == nil else { return }
    debounce = Task { [weak self] in
      guard await Task.pause(seconds: 0.45), let self else { return }
      self.debounce = nil
      self.next()
    }
  }

  /// Starts the next pass, if there is something to do and none is running.
  private func next() {
    guard active, task == nil else { return }
    let work: @Sendable (UsageIndex) async throws -> UsageSnapshot
    let further = readsFurther
    let full = enabled && (needsFull || needsRebuild)
    if full {
      let rebuild = needsRebuild
      (needsFull, needsRebuild, needsHistory, pending) = (false, false, false, [])
      work = { index in
        await index.allowFurther(further)
        return try await index.scan(rebuild: rebuild)
      }
    } else if enabled, !pending.isEmpty {
      let files = pending
      (pending, needsHistory) = ([], false)
      work = { try await $0.update(files) }
    } else if needsHistory {
      needsHistory = false
      work = { try await $0.load() }
    } else {
      return
    }
    if visibly { (busy, error) = (true, nil) }
    visibly = false
    let index = index
    // The history comes first: a long pass should not leave the page empty.
    let first = snapshot.revision == 0 && full
    task = Task {
      do {
        if first, let stored = try? await index.load() { show(stored) }
        let result = try await work(index)
        try Task.checkCancellation()
        show(result)
        if full { lastCatchUp = .now }
        if error != nil { error = nil }
      } catch is CancellationError {
        if active && enabled { error = L("Cancelled") }
      } catch { self.error = L("Indexing failed. Check permissions and free space.") }
      if busy { busy = false }
      task = nil
      next()
    }
  }

  private func show(_ result: UsageSnapshot) {
    if let date = result.scanned { scanned = date }
    // Views are drawn again only when there is something new to draw.
    if result.revision != snapshot.revision || snapshot.revision == 0 { snapshot = result }
  }

  // MARK: Prices

  /// The user's own price for a model; nil goes back to the known one.
  public func setPrice(_ price: CustomPrice?, sources: [LocalSource], model: String) {
    var own = (try? files.load([CustomPrice].self, PriceFile.custom)).flatMap { $0 } ?? []
    own.removeAll { sources.contains($0.source) && $0.model == model }
    if let price, price.valid {
      own += sources.map { CustomPrice(source: $0, model: model, input: price.input, output: price.output, cached: price.cached) }
    }
    save(own, PriceFile.custom)
  }

  public func setValuation(_ valuation: PriceValuation) { save([valuation], PriceFile.valuation) }

  public func importPrices(_ file: URL) {
    Task {
      do {
        try await index.importPrices(file)
        error = nil
        reprice()
      } catch { self.error = L("Invalid price file") }
    }
  }

  public func removeImportedPrices() {
    files.remove(PriceFile.imported)
    reprice()
  }

  private func save(_ value: some Encodable, _ name: String) {
    do {
      try files.write(try files.encode(value), name)
      reprice()
    } catch { self.error = L("Could not save the price") }
  }

  // MARK: Erasing

  /// Stops collecting and deletes the index. Logs, permission for prices and the user's prices stay.
  public func erase() async {
    guard !busy else { return }
    authorize(false)
    guard !enabled else { return }
    // A pass that ends may start the next one; nothing may show old figures afterwards.
    while let running = task { await running.value }
    busy = true
    defer { busy = false }
    do {
      try await index.clear()
      snapshot = UsageSnapshot()
      scanned = nil
      error = nil
    } catch { self.error = L("Could not delete the index") }
  }
}
