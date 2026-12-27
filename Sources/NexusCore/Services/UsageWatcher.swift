import CoreServices
import Foundation

/// One unprivileged FSEvents stream, limited to the folders the user has allowed.
/// Never retains a transcript or file name after delivering the change notification.
final class UsageWatcher {
  typealias OnChange = @Sendable (Set<URL>?) -> Void
  private final class Callback: Sendable {
    let change: OnChange
    init(_ change: @escaping OnChange) { self.change = change }
  }
  private var stream: FSEventStreamRef?
  private let queue = DispatchQueue(label: "local.nexus.usage.changes", qos: .utility)

  /// Folders that do not exist yet are left out; see `LocalUsageStore.listen`.
  init?(folders: [LogFolder], change: @escaping OnChange) {
    let paths = folders.filter(\.isReady).map(\.url.path)
    guard !paths.isEmpty else { return nil }
    let box = Callback(change)
    var context = FSEventStreamContext(
      version: 0, info: Unmanaged.passUnretained(box).toOpaque(),
      retain: { ptr in
        guard let ptr else { return nil }
        return UnsafeRawPointer(Unmanaged<Callback>.fromOpaque(ptr).retain().toOpaque())
      },
      release: { ptr in
        if let ptr { Unmanaged<Callback>.fromOpaque(ptr).release() }
      }, copyDescription: nil)
    let callback: FSEventStreamCallback = { _, info, count, raw, flags, _ in
      guard let info else { return }
      let box = Unmanaged<Callback>.fromOpaque(info).takeUnretainedValue()
      let names = raw.assumingMemoryBound(to: UnsafePointer<CChar>.self)
      var files = Set<URL>()
      for i in 0..<count {
        if flags[i]
          & UInt32(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged) != 0
        {
          box.change(nil)
          return
        }
        let path = String(cString: names[i])
        if path.hasSuffix(".jsonl") || path.hasSuffix(".jsonl.zst") || path.hasSuffix(".json") {
          files.insert(URL(fileURLWithPath: path).standardizedFileURL)
        }
      }
      if !files.isEmpty { box.change(files) }
    }
    let options = UInt32(
      kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot
        | kFSEventStreamCreateFlagNoDefer)
    let created = withExtendedLifetime(box) {
      FSEventStreamCreate(
        nil, callback, &context, paths as CFArray,
        FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3, options)
    }
    guard let created else { return nil }
    FSEventStreamSetDispatchQueue(created, queue)
    guard FSEventStreamStart(created) else {
      FSEventStreamInvalidate(created)
      FSEventStreamRelease(created)
      return nil
    }
    stream = created
  }

  deinit {
    if let stream {
      FSEventStreamStop(stream)
      FSEventStreamInvalidate(stream)
      FSEventStreamRelease(stream)
    }
  }
}

/// Finds changes that no notification announced. Some tools keep a log open for hours, and the file
/// system then reports nothing until they close it. Only looks at sizes and dates.
actor RecentUsageFiles {
  struct Stamp: Equatable, Sendable {
    var modified: Double
    var length: Int64
    var inode: UInt64
    init?(_ file: URL) {
      var meta = stat()
      guard lstat(file.path, &meta) == 0, meta.st_mode & S_IFMT == S_IFREG else { return nil }
      modified = Double(meta.st_mtimespec.tv_sec) + Double(meta.st_mtimespec.tv_nsec) / 1e9
      length = meta.st_size
      inode = meta.st_ino
    }
  }
  /// How often all folders are walked while something is going on; less often when nothing is.
  static let discoveryInterval: TimeInterval = 15
  /// Upper bound on files looked at in every poll.
  static let limit = 24
  let folders: [LogFolder]
  private var stamps = [URL: Stamp]()
  /// Size and date of every log at the last walk.
  private var seen = [String: UsageLedger.FileState]()
  private var ready = Set<LogFolder>()
  private var nextDiscovery = Date.distantPast
  private(set) var lastChange = Date.now

  init(folders: [LogFolder]) { self.folders = folders }
  init(roots: [URL]) { self.init(folders: roots.map { LogFolder(source: .claude, url: $0) }) }

  /// Starts polling files a directory event reported, so later appends are seen within one poll even
  /// when the writer keeps the file open and further events are coalesced (Codex rollouts).
  func track(_ files: Set<URL>) {
    lastChange = .now
    for file in files where stamps[file] == nil {
      if let stamp = Stamp(file) { stamps[file] = stamp }
    }
    trim()
  }

  func isTracked(_ file: URL) -> Bool { stamps.keys.contains { $0.path == file.path } }

  private func trim() {
    guard stamps.count > Self.limit else { return }
    let keep = Set(stamps.sorted { $0.value.modified > $1.value.modified }.prefix(Self.limit).map(\.key))
    stamps = stamps.filter { keep.contains($0.key) }
  }

  /// Seconds until the next look: short while a tool is writing, longer the longer nothing happens.
  func pause(background: Bool) -> Double {
    let quiet = Date.now.timeIntervalSince(lastChange)
    return (quiet < 120 ? 2 : quiet < 1_800 ? 5 : 15) * (background ? 2.5 : 1)
  }

  /// Files that changed since the last call. The first walk reports what was written in the last day.
  func changes() -> Set<URL> {
    var changed = Set<URL>()
    let first = nextDiscovery == .distantPast
    if Date.now >= nextDiscovery {
      var now = [String: UsageLedger.FileState](), found = Set<LogFolder>()
      for folder in folders {
        let list = withoutDownloads(folder.list)
        if Task.isCancelled { return [] }
        if list.condition == .ready { found.insert(folder) }
        for file in list.files {
          now[file.id] = file.state
          let fresh = Date.now.timeIntervalSince1970 - file.modified < 86_400
          guard first ? fresh : seen[file.id] != file.state else { continue }
          let url = URL(fileURLWithPath: file.path).standardizedFileURL
          if stamps[url] == nil { changed.insert(url) }
          if fresh, let stamp = Stamp(url), stamps[url] == nil { stamps[url] = stamp }
        }
      }
      (seen, ready) = (now, found)
      trim()
      let quiet = Date.now.timeIntervalSince(lastChange)
      nextDiscovery = .now.addingTimeInterval(Self.discoveryInterval * (quiet < 600 ? 1 : quiet < 3_600 ? 4 : 20))
    }
    for (file, old) in stamps {
      let new = Stamp(file)
      if new != old {
        stamps[file] = new
        if new != nil { changed.insert(file) }
      }
    }
    if !changed.isEmpty { lastChange = .now }
    return changed
  }

  /// Folders that existed at the last walk.
  func present() -> Set<LogFolder> { ready }
}
