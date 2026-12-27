import Darwin
import Foundation

/// A folder in which a tool keeps its logs, and the rule for which files in it are logs. Everything else
/// is left alone: other files, hidden folders, links, other volumes, files that are only in the cloud.
struct LogFolder: Sendable, Hashable {
  let source: LocalSource
  let url: URL
  /// Needs the permission for further tools, not only the one for Claude Code and Codex.
  var further = false

  /// The same folder with fictional logs, for development runs.
  func moved(into samples: URL) -> LogFolder {
    let name: String =
      switch source {
      case .claude: further ? "claude-config" : "claude"
      case .codex: further ? "codex-archive" : "codex"
      case .cowork: "cowork"
      case .gemini: "gemini"
      case .antigravity: "antigravity"
      }
    return LogFolder(source: source, url: samples.appendingPathComponent(name), further: further)
  }

  /// How the folder is shown.
  var place: String {
    let home = FileManager.default.homeDirectoryForCurrentUser.path, path = url.path
    return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
  }

  static let standard: [LogFolder] = {
    let home = FileManager.default.homeDirectoryForCurrentUser
    func folder(_ source: LocalSource, _ path: String, further: Bool = true) -> LogFolder {
      LogFolder(source: source, url: home.appendingPathComponent(path, isDirectory: true), further: further)
    }
    return [
      folder(.claude, ".claude/projects", further: false), folder(.claude, ".config/claude/projects"),
      folder(.codex, ".codex/sessions", further: false), folder(.codex, ".codex/archived_sessions"),
      folder(.cowork, "Library/Application Support/Claude/local-agent-mode-sessions"), folder(.gemini, ".gemini/tmp"),
      folder(.antigravity, ".gemini/antigravity-cli/brain"),
    ]
  }()

  // MARK: Which files

  /// Where logs lie below the folder: up to `depth` levels of any name, then these folders.
  private var layout: (depth: Int, names: [String], recursive: Bool) {
    switch source {
    case .claude, .codex: (0, [], true)
    case .cowork: (3, [".claude", "projects"], true)
    case .gemini: (1, ["chats"], true)
    case .antigravity: (1, [".system_generated", "logs"], false)
    }
  }

  /// How many of the fixed names have been passed after entering a subfolder; nil if no log can lie there.
  private func enter(_ name: String, passed: Int, level: Int) -> Int? {
    let (depth, names, recursive) = layout, hidden = name.hasPrefix(".")
    if passed == names.count { return recursive && !hidden ? passed : nil }
    if name == names[passed] { return passed + 1 }
    return passed == 0 && level <= depth && !hidden ? 0 : nil
  }

  private func isLog(_ name: String) -> Bool {
    if name.hasPrefix(".") { return false }
    return switch source {
    case .claude, .cowork: name.hasSuffix(".jsonl")
    // Codex compresses conversations that have not been continued for a week.
    case .codex: name.hasSuffix(".jsonl") || name.hasSuffix(".jsonl.zst")
    // One document per conversation until version 0.39.
    case .gemini: name.hasSuffix(".jsonl") || (name.hasPrefix("session-") && name.hasSuffix(".json"))
    case .antigravity: name == "transcript_full.jsonl" || name == "transcript.jsonl"
    }
  }

  /// The real path of the folder and its volume, or why it is not read.
  private func open() -> (UsageFolder.State, path: String, device: dev_t) {
    var meta = stat(), volume = statfs()
    guard lstat(url.path, &meta) == 0 else { return (errno == ENOENT || errno == ENOTDIR ? .missing : .unreadable, "", 0) }
    guard meta.st_mode & S_IFMT == S_IFDIR, url.standardizedFileURL.path == url.resolvingSymlinksInPath().path,
      let real = realpath(url.path, nil)
    else { return (.refused, "", 0) }
    defer { free(real) }
    guard statfs(real, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0 else { return (.refused, "", 0) }
    guard access(real, R_OK | X_OK) == 0 else { return (.unreadable, "", 0) }
    return (.ready, String(cString: real), meta.st_dev)
  }

  var isReady: Bool { open().0 == .ready }

  // MARK: Finding them

  struct Listing: Sendable {
    var condition = UsageFolder.State.ready
    var files = [LogFile]()
    /// Files with several names on disk, or that are not on this Mac at the moment.
    var skipped = 0
    var unreadable = 0
  }

  /// Every log in the folder, without opening any.
  func list() -> Listing {
    var result = Listing()
    let (condition, root, device) = open()
    result.condition = condition
    guard condition == .ready, let start = strdup(root) else { return result }
    defer { free(start) }
    var arguments: [UnsafeMutablePointer<CChar>?] = [start, nil]
    // Does not follow links or leave the volume.
    guard let tree = fts_open(&arguments, FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR, nil) else {
      result.condition = .unreadable
      return result
    }
    defer { fts_close(tree) }
    while let entry = fts_read(tree), !Task.isCancelled {
      let e = entry.pointee, level = Int(e.fts_level)
      switch Int32(e.fts_info) {
      case FTS_D where level > 0:
        let name = Self.name(e), local = e.fts_statp.pointee.st_flags & UInt32(SF_DATALESS) == 0
        if local, let passed = enter(name, passed: Int(e.fts_parent.pointee.fts_number), level: level) {
          entry.pointee.fts_number = passed
        } else {
          fts_set(tree, entry, FTS_SKIP)
        }
      case FTS_F where level > 0:
        guard Int(e.fts_parent.pointee.fts_number) == layout.names.count else { break }
        let name = Self.name(e)
        guard isLog(name) else { break }
        if let file = LogFile(self, String(cString: e.fts_path), name, e.fts_statp.pointee, device) {
          result.files.append(file)
        } else {
          result.skipped += 1
        }
      case FTS_DNR, FTS_ERR, FTS_NS: result.unreadable += 1
      default: break
      }
    }
    return result
  }

  private static func name(_ e: FTSENT) -> String {
    // The name is the last part of the path; `fts_name` itself is a C array without a length.
    let length = Int(e.fts_namelen), path = UnsafeRawPointer(e.fts_path!)
    return String(decoding: UnsafeRawBufferPointer(start: path + Int(e.fts_pathlen) - length, count: length), as: UTF8.self)
  }

  /// The log a change notification is about, nil when it is none of this folder.
  func file(at changed: URL) -> LogFile? {
    let path = changed.standardizedFileURL.path, prefix = url.standardizedFileURL.path + "/"
    guard changed.isFileURL, path.hasPrefix(prefix) else { return nil }
    let parts = path.dropFirst(prefix.count).split(separator: "/").map(String.init)
    guard let name = parts.last, isLog(name) else { return nil }
    var passed = 0
    for (i, part) in parts.dropLast().enumerated() {
      guard let next = enter(part, passed: passed, level: i + 1) else { return nil }
      passed = next
    }
    guard passed == layout.names.count, changed.resolvingSymlinksInPath().path == path else { return nil }
    let (condition, root, device) = open()
    var meta = stat()
    let real = root + "/" + parts.joined(separator: "/")
    guard condition == .ready, lstat(real, &meta) == 0 else { return nil }
    return LogFile(self, real, name, meta, device)
  }
}

/// One log as it lies on disk. Its path is only used to open it and never stored.
struct LogFile: Sendable {
  let folder: LogFolder
  let path: String
  let name: String
  let size: Int64
  let modified: Double
  /// Survives renaming and moving.
  let id: String
  private let device: dev_t, inode: ino_t

  fileprivate init?(_ folder: LogFolder, _ path: String, _ name: String, _ meta: stat, _ device: dev_t) {
    guard meta.st_mode & S_IFMT == S_IFREG, meta.st_nlink == 1, meta.st_dev == device,
      meta.st_flags & UInt32(SF_DATALESS) == 0
    else { return nil }
    (self.folder, self.path, self.name, self.device, inode) = (folder, path, name, device, meta.st_ino)
    size = meta.st_size
    modified = Double(meta.st_mtimespec.tv_sec) + Double(meta.st_mtimespec.tv_nsec) / 1e9
    id = "\(folder.source.rawValue)/\(meta.st_dev)/\(meta.st_ino)"
  }

  var state: UsageLedger.FileState { .init(size: size, mtime: modified) }
  var isCompressed: Bool { name.hasSuffix(".zst") }
  /// The same for a log and its compressed form.
  var nameTag: String { folder.source == .antigravity ? tag(conversation + name) : tag(isCompressed ? String(name.dropLast(4)) : name) }
  /// Antigravity names its conversations only by their folder.
  var conversation: String { tag((path as NSString).pathComponents.dropLast(3).last ?? "") }

  /// Opens exactly this file, never what a link has put in its place meanwhile.
  func open() -> LogHandle? {
    let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    let handle = LogHandle(fd)
    var meta = stat()
    guard fstat(fd, &meta) == 0, meta.st_ino == inode, meta.st_dev == device else { return nil }
    return handle
  }
}

/// An open log.
final class LogHandle {
  private let fd: Int32
  private(set) var bytesRead = 0

  fileprivate init(_ fd: Int32) { self.fd = fd }
  deinit { close(fd) }

  func read(_ buffer: UnsafeMutableRawBufferPointer, at offset: UInt64) throws -> Int {
    while true {
      let n = pread(fd, buffer.baseAddress, buffer.count, off_t(offset))
      if n >= 0 {
        bytesRead += n
        return n
      }
      if errno != EINTR { throw UsageFailure.source }
    }
  }
  func read(_ count: Int, at offset: UInt64 = 0) throws -> Data {
    var data = Data(count: count), have = 0
    while have < count {
      let n = try data.withUnsafeMutableBytes { try read(UnsafeMutableRawBufferPointer(rebasing: $0[have...]), at: offset + UInt64(have)) }
      if n == 0 { break }
      have += n
    }
    return data.prefix(have)
  }
  /// Recognizes what has been read by its beginning and its end, to notice when a log was replaced or
  /// rewritten.
  func signature(_ end: UInt64) throws -> String {
    let tail = min(end, UInt64(Self.tail)), length = Int(min(end, UInt64(Self.head)))
    if head.count < length { head = try read(length) }
    return Self.signature(head: head.prefix(length), tail: try read(Int(tail), at: end - tail))
  }
  private var head = Data()
  static let head = 128, tail = 192
  static func signature(head: Data, tail: Data) -> String { digest(head + tail) }
}

/// Reading a file that is only in the cloud would download it. This forbids that to the current thread.
func withoutDownloads<T>(_ body: () throws -> T) rethrows -> T {
  let before = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
  setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
  defer { setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, max(before, 0)) }
  return try body()
}

/// Cuts a stream of bytes into lines. A line is handed out once its end has arrived.
struct LineCutter {
  static let limit = 16 << 20
  /// Bytes up to the end of the last complete line.
  private(set) var position: UInt64
  private var rest = [UInt8]()
  private var tooLong = false

  init(at position: UInt64 = 0) { self.position = position }

  /// Calls `body` for every line that ends in `bytes`; with nil for one too long to be read.
  mutating func feed(_ bytes: UnsafeRawBufferPointer, _ body: (UnsafeRawBufferPointer?) throws -> Void) rethrows {
    var start = 0
    while start < bytes.count, let end = memchr(bytes.baseAddress! + start, 10, bytes.count - start) {
      let stop = UnsafeRawPointer(end) - bytes.baseAddress!
      let piece = UnsafeRawBufferPointer(rebasing: bytes[start..<stop])
      let length = tooLong ? 0 : rest.count + piece.count
      if tooLong {
        try body(nil)
      } else if rest.isEmpty {
        if !piece.isEmpty { try body(piece) }
      } else {
        rest.append(contentsOf: piece)
        try rest.withUnsafeBytes { try body($0) }
      }
      position += UInt64(tooLong ? dropped + piece.count : length) + 1
      (tooLong, dropped) = (false, 0)
      rest.removeAll(keepingCapacity: rest.capacity < 1 << 20)
      start = stop + 1
    }
    guard start < bytes.count else { return }
    let tail = bytes[start...]
    if tooLong {
      dropped += tail.count
    } else if rest.count + tail.count > Self.limit {
      (tooLong, dropped) = (true, rest.count + tail.count)
      rest = []
    } else {
      rest.append(contentsOf: tail)
    }
  }
  private var dropped = 0

  /// The end of a file that will not grow any more.
  mutating func finish(_ body: (UnsafeRawBufferPointer?) throws -> Void) rethrows {
    if tooLong { try body(nil) } else if !rest.isEmpty { try rest.withUnsafeBytes { try body($0) } }
    position += UInt64(tooLong ? dropped : rest.count)
    (rest, tooLong, dropped) = ([], false, 0)
  }
}

/// A cheap look at a line, to parse only those that can matter. Nearly all of a log is conversation.
enum LineFilter {
  /// False only when the line is a complete object that certainly holds nothing to count.
  static func matters(_ line: UnsafeRawBufferPointer, _ source: LocalSource) -> Bool {
    var end = line.count
    while end > 0, line[end - 1] == 13 || line[end - 1] == 32 { end -= 1 }
    if end == 0 { return false }
    // Anything that does not look like an object goes to the parser, which reports what is damaged.
    guard end > 3, line[0] == UInt8(ascii: "{"), line[1] == UInt8(ascii: "\""), line[end - 1] == UInt8(ascii: "}") else { return true }
    switch source {
    case .claude, .cowork: return contains(line, #""usage""#)
    case .gemini: return contains(line, #""tokens""#) || contains(line, #""sessionId""#)
    case .antigravity: return contains(line, #"_tokens""#)
    case .codex:
      // The kind of a line stands at its beginning.
      let head = UnsafeRawBufferPointer(rebasing: line.prefix(400))
      if let kind = value(after: #""type":""#, in: head) {
        if kind.text == "response_item" { return false }
        if codex.contains(kind.text) { return true }
        if kind.text == "event_msg", let inner = value(after: #""type":""#, in: UnsafeRawBufferPointer(rebasing: head[kind.end...])) {
          return codex.contains(inner.text)
        }
      }
      return codex.contains { contains(line, "\"\($0)\"") }
    }
  }
  private static let codex: Set<String> = ["token_count", "token_usage_record", "session_meta", "turn_context", "thread_settings_applied"]

  private static func contains(_ line: UnsafeRawBufferPointer, _ text: StaticString) -> Bool {
    memmem(line.baseAddress!, line.count, text.utf8Start, text.utf8CodeUnitCount) != nil
  }
  private static func contains(_ line: UnsafeRawBufferPointer, _ text: String) -> Bool {
    text.utf8CString.withUnsafeBytes { memmem(line.baseAddress!, line.count, $0.baseAddress!, $0.count - 1) } != nil
  }
  private static func value(after key: StaticString, in head: UnsafeRawBufferPointer) -> (text: String, end: Int)? {
    guard let base = head.baseAddress, let hit = memmem(base, head.count, key.utf8Start, key.utf8CodeUnitCount) else { return nil }
    let start = UnsafeRawPointer(hit) - base + key.utf8CodeUnitCount
    guard let stop = head[start...].firstIndex(of: UInt8(ascii: "\"")) else { return nil }
    return (String(decoding: head[start..<stop], as: UTF8.self), stop)
  }
}
