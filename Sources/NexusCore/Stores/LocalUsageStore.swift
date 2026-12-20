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
  @ObservationIgnored private var generation = 0

  init(directory: URL, index: UsageIndex? = nil) {
    files = JSONFileStore(directory: directory)
    self.index = index ?? UsageIndex(directory: directory)
    enabled = (try? files.load(Bool.self, "enabled.json")) == true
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
    guard enabled, fallback != nil, debounce == nil, task == nil, needsFull || !pending.isEmpty
    else { return }
    debounce = Task { [weak self] in
      guard await Task.pause(seconds: 0.45), let self else { return }
      self.debounce = nil
      guard self.task == nil, self.enabled, self.fallback != nil else { return }
      let changes = self.needsFull ? nil : self.pending
      self.pending.removeAll()
      self.needsFull = false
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
      } catch is CancellationError { self.error = L("Cancelled") } catch UsageFailure.invalidPrices
      { self.error = L("Invalid price file") } catch {
        self.error = L("Indexing or import failed. Check format, permissions and free space.")
      }
    }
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
