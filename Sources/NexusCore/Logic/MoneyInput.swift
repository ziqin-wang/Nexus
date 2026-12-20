import Foundation

public enum MoneyInput {
  public static let codes = ["CNY", "USD", "TRY", "EUR", "GBP", "JPY", "HKD", "TWD", "KRW", "SGD"]
  public static let symbols = [
    "CNY": "¥", "USD": "$", "TRY": "₺", "EUR": "€", "GBP": "£", "JPY": "¥", "HKD": "HK$",
    "TWD": "NT$", "KRW": "₩", "SGD": "S$",
  ]

  public static func parse(_ raw: String, code: String, locale: Locale = .current) -> Decimal? {
    var text = raw.folding(options: .widthInsensitive, locale: locale).trimmingCharacters(
      in: .whitespacesAndNewlines)
    for marker in [code, symbols[code] ?? ""] where !marker.isEmpty {
      if text.hasPrefix(marker) {
        text.removeFirst(marker.count)
      } else if text.hasSuffix(marker) {
        text.removeLast(marker.count)
      } else {
        continue
      }
      text = text.trimmingCharacters(in: .whitespaces)
      break
    }
    guard !text.isEmpty, text.count <= 40,
      text.utf8.allSatisfy({ (48...57).contains($0) || $0 == 44 || $0 == 46 })
    else { return nil }
    var whole = text
    var fraction = ""
    if let last = text.lastIndex(where: { $0 == "." || $0 == "," }) {
      let sep = text[last]
      let tail = String(text[text.index(after: last)...])
      if (1...2).contains(tail.count) {
        whole = String(text[..<last])
        guard !whole.contains(sep) else { return nil }
        fraction = "." + tail
      } else if tail.count != 3 || String(sep) != locale.groupingSeparator {
        return nil
      }
    }
    if whole.contains(",") && whole.contains(".") { return nil }
    let parts = whole.split(
      omittingEmptySubsequences: false, whereSeparator: { $0 == "." || $0 == "," })
    guard !whole.isEmpty,
      parts.count == 1
        || ((1...3).contains(parts[0].count) && parts[0].first != "0"
          && parts.dropFirst().allSatisfy { $0.count == 3 })
    else { return nil }
    guard
      let amount = Decimal(
        string: parts.joined() + fraction, locale: Locale(identifier: "en_US_POSIX")),
      amount < 1_000_000_000
    else { return nil }
    return amount
  }
}
