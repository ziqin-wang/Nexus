import Foundation

/// Reads Zstandard (RFC 8878), which macOS cannot. Codex compresses conversations that have not been
/// continued for a week. Works block by block, so a log never lies in memory as a whole. Checksums are
/// not compared: a damaged log shows up as lines that cannot be read.
final class ZstdDecoder {
  enum Failure: Error { case damaged, unsupported }

  struct Header {
    var length: Int
    var window: Int
    /// Size of the content, when the frame states it.
    var content: UInt64?
    var hasChecksum: Bool

    /// Needs the first 18 bytes of the frame.
    init(_ data: Data) throws {
      let b = [UInt8](data)
      func value(_ at: Int, _ count: Int) throws -> UInt64 {
        guard b.count >= at + count else { throw Failure.damaged }
        return b[at..<(at + count)].reversed().reduce(0) { $0 << 8 | UInt64($1) }
      }
      guard try value(0, 4) == 0xFD2F_B528, b.count > 5, b[4] & 0x08 == 0 else { throw Failure.damaged }
      let flags = b[4], single = flags & 0x20 != 0
      hasChecksum = flags & 0x04 != 0
      length = 5
      window = 0
      if !single {
        let base = 1 << (10 + Int(b[5] >> 3))
        window = base + base / 8 * Int(b[5] & 7)
        length += 1
      }
      let dictionary = [0, 1, 2, 4][Int(flags & 3)]
      guard try value(length, dictionary) == 0 else { throw Failure.unsupported }
      length += dictionary
      let size = [single ? 1 : 0, 2, 4, 8][Int(flags >> 6)]
      if size > 0 {
        content = try value(length, size) + (size == 2 ? 256 : 0)
        length += size
      }
      if let content, single || content < UInt64(window) { window = Int(clamping: content) }
      guard window <= 128 << 20 else { throw Failure.unsupported }
    }
  }

  private static let blockLimit = 128 << 10

  /// Calls `body` with each stretch of the content, in order. `read` returns up to `count` bytes.
  static func decode(_ read: (_ count: Int, _ offset: UInt64) throws -> Data, _ body: (UnsafeRawBufferPointer) throws -> Void) throws {
    var at: UInt64 = 0
    func number(_ count: Int) throws -> Int {
      let d = try read(count, at)
      guard d.count == count else { throw Failure.damaged }
      at += UInt64(count)
      return d.reversed().reduce(0) { $0 << 8 | Int($1) }
    }
    while true {
      let head = try read(18, at)
      if head.isEmpty { return }
      if head.count >= 8, head[head.startIndex] & 0xF0 == 0x50, head.dropFirst().prefix(3).elementsEqual([0x2A, 0x4D, 0x18]) {
        at += 4  // a frame that is meant to be skipped
        let length = try number(4)
        at += UInt64(length)
        continue
      }
      let header = try Header(head)
      at += UInt64(header.length)
      let frame = ZstdDecoder(window: header.window)
      var last = false
      while !last {
        let info = try number(3), size = info >> 3
        last = info & 1 == 1
        guard size <= blockLimit else { throw Failure.damaged }
        let data = try read(info >> 1 & 3 == 1 ? 1 : size, at)
        at += UInt64(data.count)
        guard data.count == (info >> 1 & 3 == 1 ? 1 : size) else { throw Failure.damaged }
        try body(try frame.block(info >> 1 & 3, data, size))
      }
      if header.hasChecksum { at += 4 }
    }
  }

  // MARK: Frame

  private let window: Int, capacity: Int
  /// The last `window` bytes of the content and what has been added since.
  private let out: UnsafeMutablePointer<UInt8>
  private var used = 0
  private let literals = UnsafeMutablePointer<UInt8>.allocate(capacity: blockLimit)
  private var literalCount = 0
  private var huffman: (log: Int, table: [UInt16])?
  private var tables: [Table?] = [nil, nil, nil]  // literal lengths, offsets, match lengths
  private var recent = (1, 4, 8)

  private init(window: Int) {
    self.window = window
    capacity = window + max(window, 1 << 20) + Self.blockLimit
    out = .allocate(capacity: capacity)
  }
  deinit {
    out.deallocate()
    literals.deallocate()
  }

  private func block(_ kind: Int, _ data: Data, _ size: Int) throws -> UnsafeRawBufferPointer {
    if used + Self.blockLimit > capacity {
      memmove(out, out + used - window, window)
      used = window
    }
    let start = used
    switch kind {
    case 0: data.copyBytes(to: out + used, count: size)
    case 1: memset(out + used, Int32(data.first ?? 0), size)
    case 2:
      // Room behind the data, because bits are fetched eight bytes at a time.
      var padded = [UInt8](data)
      padded.append(contentsOf: repeatElement(0, count: 8))
      try padded.withUnsafeBufferPointer { b in
        var at = 0
        try readLiterals(b.baseAddress!, size, &at)
        try readSequences(b.baseAddress!, size, &at)
      }
    default: throw Failure.damaged
    }
    if kind != 2 { used += size }
    return UnsafeRawBufferPointer(start: out + start, count: used - start)
  }

  // MARK: Bits

  /// Bits of a stream that is read from its end. Beyond its start there are only zeros.
  private struct Bits {
    let base: UnsafePointer<UInt8>
    var left: Int

    init(_ base: UnsafePointer<UInt8>, _ count: Int) throws {
      guard count > 0, base[count - 1] != 0 else { throw Failure.damaged }
      self.base = base
      left = count * 8 - base[count - 1].leadingZeroBitCount - 1
    }
    @inline(__always) func peek(_ n: Int) -> Int {
      let at = left - n
      if at >= 0 {
        let word = UnsafeRawPointer(base + at >> 3).loadUnaligned(as: UInt64.self)
        return Int(truncatingIfNeeded: word >> UInt64(at & 7) & (1 << UInt64(n) - 1))
      }
      guard left > 0 else { return 0 }
      let word = UnsafeRawPointer(base).loadUnaligned(as: UInt64.self)
      return Int(truncatingIfNeeded: word & (1 << UInt64(left) - 1)) << -at
    }
    @inline(__always) mutating func read(_ n: Int) -> Int {
      defer { left -= n }
      return peek(n)
    }
  }

  // MARK: Entropy tables

  private struct Table {
    var log: Int
    /// Symbol, number of bits to read, and what to add for the next state.
    var entries: [(symbol: UInt8, bits: UInt8, base: UInt16)]

    init(symbol: UInt8) { (log, entries) = (0, [(symbol, 0, 0)]) }

    init(_ log: Int, _ shares: [Int]) throws {
      let size = 1 << log
      self.log = log
      entries = Array(repeating: (0, 0, 0), count: size)
      var next = shares.map { max($0, $0 == -1 ? 1 : 0) }, high = size
      for (s, share) in shares.enumerated() where share == -1 {
        high -= 1
        guard high >= 0 else { throw Failure.damaged }
        entries[high].symbol = UInt8(s)
      }
      let step = size >> 1 + size >> 3 + 3
      var at = 0
      for (s, share) in shares.enumerated() where share > 0 {
        for _ in 0..<share {
          entries[at].symbol = UInt8(s)
          repeat { at = (at + step) & (size - 1) } while at >= high
        }
      }
      guard at == 0 else { throw Failure.damaged }
      for i in entries.indices {
        let s = Int(entries[i].symbol), state = next[s]
        next[s] += 1
        let bits = log - (Int.bitWidth - 1 - state.leadingZeroBitCount)
        guard bits >= 0 else { throw Failure.damaged }
        entries[i].bits = UInt8(bits)
        entries[i].base = UInt16(truncatingIfNeeded: state << bits - size)
      }
    }

    /// Reads a table's description, which starts at `at`.
    init(_ b: UnsafePointer<UInt8>, _ end: Int, _ at: inout Int, symbols: Int, maxLog: Int) throws {
      var bit = at * 8
      func read(_ n: Int) throws -> Int {
        guard bit + n <= end * 8 else { throw Failure.damaged }
        defer { bit += n }
        let word = UnsafeRawPointer(b + bit >> 3).loadUnaligned(as: UInt32.self)
        return Int(word >> UInt32(bit & 7)) & (1 << n - 1)
      }
      let log = try read(4) + 5
      guard log <= maxLog else { throw Failure.damaged }
      var left = 1 << log, shares = [Int]()
      while left > 0 {
        guard shares.count < symbols else { throw Failure.damaged }
        let n = Int.bitWidth - (left + 1).leadingZeroBitCount, low = 1 << (n - 1) - 1, spare = 1 << n - 1 - (left + 1)
        // The smallest values take one bit less. At the very end that bit may not exist.
        let short = try read(n - 1)
        var value = short
        if short >= spare, try read(1) == 1 { value = short + low + 1 - spare }
        let share = value - 1
        left -= share < 0 ? 1 : share
        shares.append(share)
        if share == 0 {
          var more = 3
          while more == 3 {
            more = try read(2)
            shares.append(contentsOf: repeatElement(0, count: more))
          }
        }
      }
      guard left == 0, shares.count <= symbols else { throw Failure.damaged }
      at = (bit + 7) >> 3
      try self.init(log, shares)
    }
  }

  // MARK: Literals

  private func readLiterals(_ b: UnsafePointer<UInt8>, _ end: Int, _ at: inout Int) throws {
    guard end > 0 else { throw Failure.damaged }
    let kind = b[0] & 3, format = Int(b[0] >> 2 & 3)
    if kind < 2 {
      let length = [1, 2, 1, 3][format]
      guard end >= length else { throw Failure.damaged }
      let head = Int(b[0]) | (length > 1 ? Int(b[1]) << 8 : 0) | (length > 2 ? Int(b[2]) << 16 : 0)
      literalCount = head >> (length == 1 ? 3 : 4)
      at = length
      guard literalCount <= Self.blockLimit, at + (kind == 0 ? literalCount : 1) <= end else { throw Failure.damaged }
      if kind == 0 {
        memcpy(literals, b + at, literalCount)
        at += literalCount
      } else {
        memset(literals, Int32(b[at]), literalCount)
        at += 1
      }
      return
    }
    let length = [3, 3, 4, 5][format], bits = [10, 10, 14, 18][format]
    guard end >= length else { throw Failure.damaged }
    let head = (0..<length).reduce(0) { $0 | Int(b[$1]) << ($1 * 8) }
    literalCount = head >> 4 & (1 << bits - 1)
    let stop = length + head >> (4 + bits) & (1 << bits - 1)
    at = length
    guard literalCount <= Self.blockLimit, stop <= end else { throw Failure.damaged }
    if kind == 2 { try readHuffman(b, stop, &at) }
    guard let huffman else { throw Failure.damaged }
    func stream(_ from: Int, _ to: Int, _ start: Int, _ count: Int) throws {
      guard from < to, to <= stop else { throw Failure.damaged }
      var bits = try Bits(b + from, to - from)
      huffman.table.withUnsafeBufferPointer { table in
        for i in 0..<count {
          let entry = table[bits.peek(huffman.log)]
          literals[start + i] = UInt8(truncatingIfNeeded: entry)
          bits.left -= Int(entry >> 8)
        }
      }
      guard bits.left == 0 else { throw Failure.damaged }
    }
    if format == 0 {
      try stream(at, stop, 0, literalCount)
    } else {
      guard at + 6 <= stop else { throw Failure.damaged }
      let sizes = (0..<3).map { Int(b[at + $0 * 2]) | Int(b[at + $0 * 2 + 1]) << 8 }
      let part = (literalCount + 3) / 4
      guard part * 3 <= literalCount else { throw Failure.damaged }
      var from = at + 6
      for (i, size) in sizes.enumerated() {
        try stream(from, from + size, part * i, part)
        from += size
      }
      try stream(from, stop, part * 3, literalCount - part * 3)
    }
    at = stop
  }

  private func readHuffman(_ b: UnsafePointer<UInt8>, _ end: Int, _ at: inout Int) throws {
    guard at < end else { throw Failure.damaged }
    let head = Int(b[at])
    var weights = [Int]()
    at += 1
    if head >= 128 {
      let count = head - 127
      guard at + (count + 1) / 2 <= end else { throw Failure.damaged }
      weights = (0..<count).map { Int($0 % 2 == 0 ? b[at + $0 / 2] >> 4 : b[at + $0 / 2] & 15) }
      at += (count + 1) / 2
    } else {
      let stop = at + head
      guard stop <= end else { throw Failure.damaged }
      let table = try Table(b, stop, &at, symbols: 256, maxLog: 6)
      var bits = try Bits(b + at, stop - at)
      var states = (bits.read(table.log), bits.read(table.log))
      func next(_ state: Int) -> Int {
        let e = table.entries[state]
        return Int(e.base) + bits.read(Int(e.bits))
      }
      // Two states take turns until the bits run out; then the other one has a last symbol.
      while true {
        weights.append(Int(table.entries[states.0].symbol))
        let state = next(states.0)
        states = (states.1, state)
        if bits.left < 0 {
          weights.append(Int(table.entries[states.0].symbol))
          break
        }
        guard weights.count < 255 else { throw Failure.damaged }
      }
      at = stop
    }
    // The last weight is not stored: it completes the sum to a power of two.
    let sum = weights.reduce(0) { $0 + ($1 > 0 ? 1 << ($1 - 1) : 0) }
    guard sum > 0, weights.count < 256, weights.allSatisfy({ $0 <= 11 }) else { throw Failure.damaged }
    let log = Int.bitWidth - sum.leadingZeroBitCount, rest = 1 << log - sum
    guard log <= 11, rest & (rest - 1) == 0 else { throw Failure.damaged }
    weights.append(Int.bitWidth - rest.leadingZeroBitCount)
    var table = [UInt16](repeating: 0, count: 1 << log), at = 0
    for weight in 1...log {
      for (symbol, w) in weights.enumerated() where w == weight {
        let span = 1 << (weight - 1)
        guard at + span <= table.count else { throw Failure.damaged }
        let entry = UInt16(symbol) | UInt16(log + 1 - weight) << 8
        for i in at..<(at + span) { table[i] = entry }
        at += span
      }
    }
    huffman = (log, table)
  }

  // MARK: Sequences

  private static let lengths: [(base: Int, bits: Int)] =
    (0..<16).map { ($0, 0) } + [
      (16, 1), (18, 1), (20, 1), (22, 1), (24, 2), (28, 2), (32, 3), (40, 3), (48, 4), (64, 6), (128, 7), (256, 8), (512, 9),
      (1024, 10), (2048, 11), (4096, 12), (8192, 13), (16384, 14), (32768, 15), (65536, 16),
    ]
  private static let matches: [(base: Int, bits: Int)] =
    (0..<32).map { ($0 + 3, 0) } + [
      (35, 1), (37, 1), (39, 1), (41, 1), (43, 2), (47, 2), (51, 3), (59, 3), (67, 4), (83, 4), (99, 5), (131, 7), (259, 8), (515, 9),
      (1027, 10), (2051, 11), (4099, 12), (8195, 13), (16387, 14), (32771, 15), (65539, 16),
    ]
  private static let usual: [Result<Table, any Error>] = [
    (6, [4, 3, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 1, 1, 1, 2, 2, 2, 2, 2, 2, 2, 2, 2, 3, 2, 1, 1, 1, 1, 1, -1, -1, -1, -1]),
    (5, [1, 1, 1, 1, 1, 1, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, -1, -1, -1, -1, -1]),
    (6, [1, 4, 3, 2, 2, 2, 2, 2, 2] + Array(repeating: 1, count: 37) + Array(repeating: -1, count: 7)),
  ].map { t in Result { try Table(t.0, t.1) } }

  private func readSequences(_ b: UnsafePointer<UInt8>, _ end: Int, _ at: inout Int) throws {
    guard at < end else { throw Failure.damaged }
    var count = Int(b[at])
    at += 1
    if count == 255 {
      guard at + 2 <= end else { throw Failure.damaged }
      count = Int(b[at]) + Int(b[at + 1]) << 8 + 0x7F00
      at += 2
    } else if count >= 128 {
      guard at < end else { throw Failure.damaged }
      count = (count - 128) << 8 + Int(b[at])
      at += 1
    }
    let limit = used + Self.blockLimit
    var literal = 0
    if count > 0 {
      guard at < end else { throw Failure.damaged }
      let modes = b[at]
      at += 1
      for (i, rule) in [(36, 9), (32, 8), (53, 9)].enumerated() {
        switch modes >> (6 - UInt8(i) * 2) & 3 {
        case 0: tables[i] = try Self.usual[i].get()
        case 1:
          guard at < end, Int(b[at]) < rule.0 else { throw Failure.damaged }
          tables[i] = Table(symbol: b[at])
          at += 1
        case 2: tables[i] = try Table(b, end, &at, symbols: rule.0, maxLog: rule.1)
        default: break  // as in the block before
        }
      }
      guard let lengths = tables[0], let offsets = tables[1], let matches = tables[2] else { throw Failure.damaged }
      var bits = try Bits(b + at, end - at)
      var l = bits.read(lengths.log), o = bits.read(offsets.log), m = bits.read(matches.log)
      try lengths.entries.withUnsafeBufferPointer { lengths in
        try offsets.entries.withUnsafeBufferPointer { offsets in
          try matches.entries.withUnsafeBufferPointer { matches in
            for i in 0..<count {
              let le = lengths[l], oe = offsets[o], me = matches[m]
              let value = 1 << Int(oe.symbol) + bits.read(Int(oe.symbol))
              let match = Self.matches[Int(me.symbol)], length = Self.lengths[Int(le.symbol)]
              let copy = match.base + bits.read(match.bits), plain = length.base + bits.read(length.bits)
              if i + 1 < count {
                l = Int(le.base) + bits.read(Int(le.bits))
                m = Int(me.base) + bits.read(Int(me.bits))
                o = Int(oe.base) + bits.read(Int(oe.bits))
              }
              guard bits.left >= 0, literal + plain <= literalCount, used + plain + copy <= limit else { throw Failure.damaged }
              memcpy(out + used, literals + literal, plain)
              literal += plain
              used += plain
              let back = offset(value, plain == 0)
              guard back > 0, back <= used else { throw Failure.damaged }
              if back >= copy {
                memcpy(out + used, out + used - back, copy)
              } else {
                for j in used..<(used + copy) { out[j] = out[j - back] }
              }
              used += copy
            }
          }
        }
      }
      guard bits.left == 0 else { throw Failure.damaged }
    }
    let rest = literalCount - literal
    guard used + rest <= limit else { throw Failure.damaged }
    memcpy(out + used, literals + literal, rest)
    used += rest
  }

  /// The three offsets used last have short names, which shift when no literals come before the copy.
  private func offset(_ value: Int, _ noLiterals: Bool) -> Int {
    if value > 3 {
      recent = (value - 3, recent.0, recent.1)
      return recent.0
    }
    switch value - 1 + (noLiterals ? 1 : 0) {
    case 0: break
    case 1: recent = (recent.1, recent.0, recent.2)
    case 2: recent = (recent.2, recent.0, recent.1)
    default: recent = (recent.0 - 1, recent.0, recent.1)
    }
    return recent.0
  }
}
