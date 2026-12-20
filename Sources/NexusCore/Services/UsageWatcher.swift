import CoreServices
import Foundation

/// One unprivileged FSEvents stream, limited to the explicitly authorized roots.
/// Never retains a transcript or file name after delivering the change notification.
final class UsageWatcher {
  typealias OnChange = @Sendable (Set<URL>?) -> Void
  private final class Callback: Sendable {
    let change: OnChange
    init(_ change: @escaping OnChange) { self.change = change }
  }
  private var stream: FSEventStreamRef?
  private let queue = DispatchQueue(label: "local.nexus.usage.changes", qos: .utility)

  init?(roots: [URL], change: @escaping OnChange) {
    let paths = roots.filter {
      $0.standardizedFileURL.path == $0.resolvingSymlinksInPath().path
        && FileManager.default.isReadableFile(atPath: $0.path)
    }.map(\.path)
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
        if path.hasSuffix(".jsonl") { files.insert(URL(fileURLWithPath: path).standardizedFileURL) }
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

/// Some filesystems coalesce notifications until a long-running writer closes its handle.
/// Only stat a bounded set of recently active files between full catch-up passes.
actor RecentUsageFiles {
  struct Stamp: Equatable {
    var seconds: Int
    var nanos: Int
    var length: Int64
    var inode: UInt64
    init?(_ file: URL) {
      var meta = stat()
      guard lstat(file.path, &meta) == 0, meta.st_mode & S_IFMT == S_IFREG else { return nil }
      seconds = meta.st_mtimespec.tv_sec
      nanos = meta.st_mtimespec.tv_nsec
      length = meta.st_size
      inode = meta.st_ino
    }
  }
  /// How often the roots are walked for recently modified files (directory events cover the rest).
  static let discoveryInterval: TimeInterval = 15
  /// Upper bound on files stat-ed every poll.
  static let limit = 24
  let roots: [URL]
  var stamps = [URL: Stamp]()
  var nextDiscovery = Date.distantPast
  init(roots: [URL]) { self.roots = roots }

  /// Starts polling files a directory event reported, so later appends are seen within one poll even
  /// when the writer keeps the file open and further events are coalesced (Codex rollouts).
  func track(_ files: Set<URL>) {
    for file in files where stamps[file] == nil {
      if let stamp = Stamp(file) { stamps[file] = stamp }
    }
    trim()
  }

  func isTracked(_ file: URL) -> Bool { stamps.keys.contains { $0.path == file.path } }

  private func trim() {
    guard stamps.count > Self.limit else { return }
    let keep = Set(stamps.sorted { $0.value.seconds > $1.value.seconds }.prefix(Self.limit).map(\.key))
    stamps = stamps.filter { keep.contains($0.key) }
  }
  func changes() -> Set<URL> {
    var changed = Set<URL>()
    if Date.now >= nextDiscovery {
      for root in roots {
        guard root.standardizedFileURL.path == root.resolvingSymlinksInPath().path,
          let it = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [
              .isRegularFileKey, .contentModificationDateKey, .isSymbolicLinkKey,
            ], options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { continue }
        var recent = [(Date, URL)]()
        for case let url as URL in it where url.pathExtension == "jsonl" {
          if Task.isCancelled { return [] }
          guard
            let v = try? url.resourceValues(forKeys: [
              .isRegularFileKey, .contentModificationDateKey, .isSymbolicLinkKey,
            ]), v.isRegularFile == true, v.isSymbolicLink != true,
            let date = v.contentModificationDate, date.timeIntervalSinceNow > -86400
          else { continue }
          recent.append((date, url))
        }
        for (_, file) in recent.sorted(by: { $0.0 > $1.0 }).prefix(12) where stamps[file] == nil {
          if let stamp = Stamp(file) {
            stamps[file] = stamp
            changed.insert(file)
          }
        }
      }
      trim()
      nextDiscovery = .now.addingTimeInterval(Self.discoveryInterval)
    }
    for (file, old) in stamps {
      let new = Stamp(file)
      if new != old {
        stamps[file] = new
        if new != nil { changed.insert(file) }
      }
    }
    return changed
  }
}
