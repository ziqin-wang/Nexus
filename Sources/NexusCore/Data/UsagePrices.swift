import Foundation

/// Price files. The name of the imported table predates the others.
enum PriceFile {
  static let imported = "prices.json", custom = "prices-custom.json", valuation = "price-valuation.json"
  /// Written by the price updater, which has a folder of its own and cannot see the usage folder.
  static let online = "prices-online.json", updates = "price-updates.json", official = "prices-official.json"
}

/// All price files put together. They are read again only after one of them has changed. A damaged file
/// is left out rather than stopping the statistics; only a bad import is reported.
struct UsagePrices {
  private let own: JSONFileStore, updates: JSONFileStore
  private var stamp = [String]()
  private var book: PriceBook?
  private(set) var exchange = ExchangeBook([])

  init(directory: URL, updates: URL? = nil) {
    own = JSONFileStore(directory: directory)
    self.updates = JSONFileStore(directory: updates ?? directory)
  }

  mutating func load() throws -> PriceBook {
    let files = [
      own.url(PriceFile.imported), own.url(PriceFile.custom), own.url(PriceFile.valuation), updates.url(PriceFile.online),
      updates.url(PriceFile.official),
    ]
    let now = files.map { url in
      var meta = stat()
      return stat(url.path, &meta) == 0 ? "\(meta.st_ino)/\(meta.st_size)/\(meta.st_mtimespec.tv_sec).\(meta.st_mtimespec.tv_nsec)" : ""
    }
    if let book, now == stamp, Date.now < book.expires { return book }
    func table(_ url: URL) -> PriceRegistry? { (try? Data(contentsOf: url)).flatMap { try? PriceRegistry.decode($0) } }
    let bundled = try PriceRegistry.bundled(), official = table(files[4])
    let next = PriceBook(
      bundled: bundled, official: official, imported: table(files[0]),
      online: (try? updates.load(OnlinePrices.self, PriceFile.online)) ?? nil,
      custom: ((try? own.load([CustomPrice].self, PriceFile.custom)) ?? nil) ?? [],
      valuation: ((try? own.load([PriceValuation].self, PriceFile.valuation)) ?? nil)?.first ?? .atUse)
    // Rates of the same day: the update has them checked later.
    var days = [String: ExchangeTable]()
    for t in (bundled.exchange ?? []) + (official?.exchange ?? []) { days[t.key] = t }
    exchange = ExchangeBook(Array(days.values))
    (stamp, book) = (now, next)
    return next
  }

  func importTable(_ file: URL) throws {
    guard file.isFileURL, (try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max) < 2_000_000
    else { throw UsageFailure.invalidPrices }
    try own.write(try JSONEncoder().encode(try PriceRegistry.decode(Data(contentsOf: file))), PriceFile.imported)
  }
}
